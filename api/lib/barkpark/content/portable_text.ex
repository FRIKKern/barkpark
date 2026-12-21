defmodule Barkpark.Content.PortableText do
  @moduledoc """
  Portable Text blocks for a plain `richText` field (owner ruling #44,
  task-db56e998e0a5ab3b).

  Portable Text (an array of `_type: "block"` nodes with `children` spans) is
  the canonical stored value: `bp seed`, the `bp make schema` skeleton,
  `@barkpark/codegen` and the React renderer already use it. Studio Classic's
  rich-text input is a contenteditable that edits HTML, so this module is the
  conversion at the Studio boundary:

    * `to_html/1` renders stored blocks as the editor's HTML on load;
    * `from_html/1` turns the HTML the editor posts back into blocks.

  A value stored as HTML before the ruling is still read (the editor shows it
  as is) and becomes blocks the next time its document is saved in Studio.

  Supported: paragraphs (`p`, `div`), headings `h1`–`h6`, `blockquote`,
  bulleted and numbered lists (`ul`/`ol` > `li`, a list nested in an item one
  `level` deeper), line breaks (`br`, stored as
  `"\\n"` in the span text), the decorators `strong`/`b`, `em`/`i`, `u`,
  `s`/`strike`/`del`, `code`, and links (`a href`, stored as a `link` mark
  definition). Other tags are dropped and their text is kept.

  A decorator or mark definition outside that set (a `highlight`, an
  `internalLink` annotation) has no editor UI, so it rides through the HTML as
  an inert `<span data-pt-mark>` / `<span data-pt-def>` and comes back as the
  stored mark; `from_html/2` reads a def back from the stored blocks by key.

  An inline object (a block child whose `_type` is not `span`, such as the
  Sanity chip `bp import` stores) rides as an inert
  `<span data-pt-object="…" contenteditable="false">` carrying the whole
  object as JSON, and comes back verbatim. Before, it printed as bare text and
  the next edit of its block stored that text as part of a plain span
  (task-600eae4cd8a05206).

  A custom block (a top-level node whose `_type` is not `block`, such as the
  `mediaModule` or `quote` of a Sanity body) rides as an inert
  `<div data-pt-block="key" contenteditable="false">` that names its type and
  a short summary, and comes back as the stored block by `_key`. Removing the
  box removes the block, and putting it back (the browser's undo) after that
  was saved brings the same block back (`PortableText.TakenOut`). A Sanity `linkAnnotation` shows as a link to its
  target (`#internal:<id>` for a document link) and keeps every field until its
  address is changed. A new link in a value whose links are `linkAnnotation`s
  is one too (task-5fe67fc396077304). A link to `#internal:<id>`, which the
  editor's document picker writes, is a `linkAnnotation` with `linkType`
  internal and an `internalLink` reference in any value
  (task-088575052b459f3e).

  A field that declares its annotations (`blocks.annotations`, or a
  `format: "portableText"` field whose `blocks` take Sanity's default) passes
  itself as `from_html/3`'s `:field` (stage S3 of the Portable Text plan).
  The object dialog edits its mark definitions, so a `data-pt-def` link keeps
  its stored def whatever its `href` says, and a bare `<a href>` becomes the
  declared `link`, else `linkAnnotation`, else the first declared annotation
  with an `href` or `url` field, shaped by the declared fields. The
  `linkAnnotation` guess of `link_dialect/2` is only for a field with no
  declaration. `:defs` and `:objects` name a mark definition or inline object
  the dialog has just made, by `_key`. `editor_vocabulary/2` is what the
  toolbar offers.

  Keys are derived from position (`"b0"`, `"b0s1"`, `"b0m0"`), so converting
  the same HTML twice gives the same blocks. That is what lets an untouched
  field keep its stored value byte for byte. An edited field keeps it per
  block: `from_html/2` returns each stored block whose HTML the edit did not
  change as it was stored, keys and all, and an edited text block keeps the
  `_key` (and the undrawn fields) of the stored block it replaces, found by
  `Barkpark.Content.PortableTextPairing`.
  """

  alias Barkpark.Content.LinkHref
  alias Barkpark.Content.PortableText.ParseMemo
  alias Barkpark.Content.PortableText.TakenOut
  alias Barkpark.Content.{PortableTextAlign, PortableTextPairing}

  @decorators %{
    "strong" => "strong",
    "b" => "strong",
    "em" => "em",
    "i" => "em",
    "u" => "underline",
    "s" => "strike-through",
    "strike" => "strike-through",
    "del" => "strike-through",
    "code" => "code"
  }

  @block_styles %{
    "p" => "normal",
    "div" => "normal",
    "h1" => "h1",
    "h2" => "h2",
    "h3" => "h3",
    "h4" => "h4",
    "h5" => "h5",
    "h6" => "h6",
    "blockquote" => "blockquote"
  }

  @doc "True for a Portable Text array (every element a `_type: \"block\"` map)."
  @spec blocks?(term()) :: boolean()
  def blocks?([_ | _] = list), do: Enum.all?(list, &match?(%{"_type" => "block"}, &1))
  def blocks?(_), do: false

  @doc """
  True for a Portable Text array as Sanity stores a body: every element is a
  `_type: "block"` map or a keyed custom block (`_type` and `_key`, such as a
  `mediaModule` or a `quote`). A PortableDoc block list carries `"type"` and
  `"id"` instead, so it is never one.
  """
  @spec value?(term()) :: boolean()
  def value?([_ | _] = list), do: Enum.all?(list, &node?/1)
  def value?(_), do: false

  defp node?(%{"_type" => "block"}), do: true

  defp node?(%{"_type" => t, "_key" => k})
       when is_binary(t) and t != "" and is_binary(k) and k != "",
       do: true

  defp node?(_), do: false

  # ── The editor's vocabulary ─────────────────────────────────────────────

  @editor_styles ~w(normal h1 h2 h3 h4 h5 h6 blockquote)
  @editor_lists ~w(bullet number)

  @doc """
  What the Classic editor's toolbar offers for a field, read from the field's
  declared `blocks` vocabulary (`Content.PortableTextValidation.vocabulary/1`),
  as the map the editor reads from `data-vocabulary`:

      %{"styles" => ["normal", "h2"], "lists" => ["bullet"],
        "decorators" => ["strong", "em"],
        "annotations" => [%{"name" => "docLink", "title" => "Link"}],
        "inline" => [%{"name" => "docBreak", "title" => "docBreak"}]}

  A kind the field leaves open is left out, and the editor shows today's
  buttons for it. A field with no vocabulary is `nil`: the editor is the one it
  was before the declaration existed. Styles and lists the HTML bridge cannot
  write (a custom style) are left out. `dialogs: false` (an editor with no
  dialog host, such as a richText inside a composite) offers no annotation or
  inline object.
  """
  @spec editor_vocabulary(map() | nil, keyword()) :: map() | nil
  def editor_vocabulary(field, opts \\ [])

  def editor_vocabulary(%{} = field, opts) do
    case Barkpark.Content.PortableTextValidation.vocabulary(field) do
      %{} = v ->
        dialogs? = Keyword.get(opts, :dialogs, true)
        blocks = Map.get(field, "blocks") || %{}

        %{}
        |> put_kind("styles", v.styles, &Enum.filter(&1, fn s -> s in @editor_styles end))
        |> put_kind("lists", v.lists, &Enum.filter(&1, fn l -> l in @editor_lists end))
        |> put_kind(
          "decorators",
          v.decorators,
          &Enum.uniq(Enum.map(&1, fn d -> mark_name(d) end))
        )
        |> put_kind("annotations", v.annotations, fn names ->
          if dialogs?, do: entries_in_order(blocks["annotations"], names), else: []
        end)
        |> put_kind("inline", v.inline, fn names ->
          if dialogs?, do: entries_in_order(blocks["inline"], names), else: []
        end)

      _ ->
        nil
    end
  end

  def editor_vocabulary(_field, _opts), do: nil

  defp put_kind(map, _key, :any, _fun), do: map
  defp put_kind(map, key, value, fun), do: Map.put(map, key, fun.(value))

  # Portable Text spells the decorator `strike-through`.
  defp mark_name("strikethrough"), do: "strike-through"
  defp mark_name(name), do: name

  # Declared entries as `%{"name", "title"}` in declaration order; names the
  # declaration leaves out (Sanity's default `link`) come last.
  defp entries_in_order(declared, names) do
    names = Map.keys(names)

    from_declared =
      for entry <- List.wrap(declared),
          name = entry_name(entry),
          name in names,
          do: %{"name" => name, "title" => entry_title(entry) || name}

    seen = Enum.map(from_declared, & &1["name"])

    (from_declared ++
       for(name <- Enum.sort(names), name not in seen, do: %{"name" => name, "title" => name}))
    |> Enum.uniq_by(& &1["name"])
  end

  defp entry_name(%{"name" => n}) when is_binary(n) and n != "", do: n
  defp entry_name(n) when is_binary(n) and n != "", do: n
  defp entry_name(_), do: nil

  defp entry_title(%{"title" => t}) when is_binary(t) and t != "", do: t
  defp entry_title(_), do: nil

  # ── Mark definitions and inline objects by `_key` ──────────────────────────

  @doc "The first mark definition with this `_key` in any block, or nil."
  @spec find_def([map()], String.t()) :: map() | nil
  def find_def(blocks, key) when is_list(blocks) do
    Enum.find_value(blocks, fn
      %{"markDefs" => defs} when is_list(defs) -> Enum.find(defs, &match?(%{"_key" => ^key}, &1))
      _ -> nil
    end)
  end

  def find_def(_blocks, _key), do: nil

  @doc "Every mark definition with this `_key` replaced by `def`, in every block."
  @spec put_def([map()], String.t(), map()) :: [map()]
  def put_def(blocks, key, def) when is_list(blocks) do
    Enum.map(blocks, fn
      %{"markDefs" => defs} = b when is_list(defs) ->
        %{b | "markDefs" => Enum.map(defs, &if(match?(%{"_key" => ^key}, &1), do: def, else: &1))}

      b ->
        b
    end)
  end

  @doc """
  The mark definition with this `_key` removed from every block, and the mark
  from every span that carries it. The text stays.
  """
  @spec drop_def([map()], String.t()) :: [map()]
  def drop_def(blocks, key) when is_list(blocks) do
    Enum.map(blocks, fn
      %{"markDefs" => defs} = b when is_list(defs) ->
        if Enum.any?(defs, &match?(%{"_key" => ^key}, &1)) do
          children =
            Enum.map(b["children"] || [], fn
              %{"marks" => marks} = span when is_list(marks) ->
                %{span | "marks" => List.delete(marks, key)}

              child ->
                child
            end)

          %{
            b
            | "markDefs" => Enum.reject(defs, &match?(%{"_key" => ^key}, &1)),
              "children" => children
          }
        else
          b
        end

      b ->
        b
    end)
  end

  @doc "The inline object with this `_key` in any block, or nil."
  @spec find_inline([map()], String.t()) :: map() | nil
  def find_inline(blocks, key) when is_list(blocks) do
    Enum.find_value(blocks, fn
      %{"_type" => "block", "children" => children} when is_list(children) ->
        Enum.find(children, &match?(%{"_type" => t, "_key" => ^key} when t != "span", &1))

      _ ->
        nil
    end)
  end

  def find_inline(_blocks, _key), do: nil

  @doc "The inline object with this `_key` replaced by `object`, in every block."
  @spec put_inline([map()], String.t(), map()) :: [map()]
  def put_inline(blocks, key, object) when is_list(blocks) do
    Enum.map(blocks, fn
      %{"_type" => "block", "children" => children} = b when is_list(children) ->
        children =
          Enum.map(children, fn
            %{"_type" => t, "_key" => ^key} when t != "span" -> object
            child -> child
          end)

        %{b | "children" => children}

      b ->
        b
    end)
  end

  @doc "The editor HTML of one inline object: the inert span `from_html/3` reads back."
  @spec inline_html(map()) :: String.t()
  def inline_html(%{} = object), do: spans_html(%{"children" => [object]})

  @doc """
  The address a link-like mark definition shows in the editor (`href`, a
  `linkAnnotation` target), or nil.
  """
  @spec def_href(map()) :: String.t() | nil
  def def_href(%{"href" => href}) when is_binary(href), do: href
  def def_href(%{"_type" => "linkAnnotation"} = def), do: link_def_href(def)
  def def_href(_def), do: nil

  # ── HTML → blocks ────────────────────────────────────────────────────────

  @token ~r/<(\/?)([a-zA-Z][a-zA-Z0-9]*)([^>]*)>|([^<]+)|(<)/

  @doc """
  Convert the editor's HTML to Portable Text blocks. `stored` is the field's
  current value: its mark definitions are what a `data-pt-def` span names, and
  a rebuilt block that renders to the same HTML as a stored one is that stored
  block. `opts`: `:field` (the field map, whose declared annotations decide
  what a link is), `:defs` and `:objects` (new mark definitions and inline
  objects by `_key`).
  """
  @spec from_html(String.t(), [map()], keyword()) :: [map()]
  def from_html(html, stored \\ [], opts \\ []) when is_binary(html),
    do: html |> read(stored, opts) |> elem(0)

  @doc """
  What the editor's HTML holds, in order: `:text` for a block with words or
  an inline object, `:empty` for an empty one, `{:box, key}` for a custom
  block. `from_html/3` with no stored blocks reads neither an empty block nor
  a box, so two posts that differ only in one read the same there
  (task-b053fb1c828b5f2c). It is that same parse: inside a `ParseMemo` it
  costs none of its own.
  """
  @spec outline(String.t(), keyword()) :: [:text | :empty | {:box, String.t()}]
  def outline(html, opts \\ []) when is_binary(html), do: html |> read([], opts) |> elem(1)

  defp read(html, stored, opts) do
    # The field counts only by its declared annotations, so the save's parse
    # (`field:`) and the desk's read of the same post with the same blocks
    # (none) are one parse (task-6a5c3e075299d4bc).
    annotations = declared_annotations(Keyword.get(opts, :field))
    made = {Map.new(Keyword.get(opts, :defs, %{})), Map.new(Keyword.get(opts, :objects, %{}))}

    # The blocks this page took out, which its undo may put back.
    taken_out = TakenOut.blocks()

    ParseMemo.parsed({html, stored, annotations, made, taken_out}, fn ->
      parse_html(html, stored, annotations, made, taken_out)
    end)
  end

  defp parse_html(html, stored, annotations, {new_defs, new_objects}, taken_out) do
    stored = if value?(stored), do: stored, else: []

    # A stored block is the newer one of a block taken out and put back.
    held = for %{"_key" => k} <- stored, into: MapSet.new(), do: k
    taken_out = Enum.reject(taken_out, &MapSet.member?(held, &1["_key"]))
    known = stored ++ taken_out

    # The inline objects the stored blocks hold, by `_key`. The editor HTML only
    # NAMES an object (its `_key` in `data-pt-object`); the object itself is
    # always taken from here, never from the client's attribute, which anyone
    # editing the HTML could rewrite.
    stored_objects =
      for %{"children" => children} <- taken_out ++ stored,
          is_list(children),
          %{"_type" => t, "_key" => k} = o <- children,
          t != "span",
          into: %{},
          do: {k, o}

    # An inline object the Studio has just made (`:objects`, by `_key`): the
    # editor names it like a stored one.
    stored_objects = Map.merge(stored_objects, new_objects)

    # The custom blocks (a `mediaModule`, a `quote`) the stored value holds, by
    # `_key`. The editor shows each as an inert `<div data-pt-block="key">`;
    # like an inline object, the block itself is always the stored one. Two
    # blocks can hold one key (`box/2`).
    stored_blocks =
      known
      |> Enum.filter(&match?(%{"_type" => t, "_key" => _} when t != "block", &1))
      |> Enum.group_by(& &1["_key"])

    state = %{
      blocks: [],
      cur: nil,
      marks: [],
      lists: [],
      links: [],
      spans: [],
      skip: 0,
      block_skip: 0,
      html: html,
      at: 0,
      till: 0,
      keep_empty: known != [],
      outline: [],
      objects: stored_objects,
      stored_blocks: stored_blocks,
      link_type: link_type(annotations, stored, html)
    }

    stored_defs =
      for %{"markDefs" => defs} <- taken_out ++ stored,
          is_list(defs),
          %{"_key" => k} = d <- defs,
          into: %{},
          do: {k, d}

    # A mark definition the Studio has just made (`:defs`, by `_key`), from
    # the annotation dialog: the editor names it like a stored one.
    stored_defs = Map.merge(stored_defs, new_defs)

    # Each token's byte range rides along, so a block knows the HTML it was
    # read from (`:src`), which `keep_stored/2` compares with a stored block.
    positions = @token |> Regex.scan(html, return: :index) |> Enum.map(&hd/1)

    final =
      @token
      |> Regex.scan(html)
      |> Enum.zip(positions)
      |> Enum.reduce(state, fn {token, {at, len}}, st ->
        step(token, %{st | at: at, till: at + len})
      end)
      |> Map.merge(%{at: byte_size(html), till: byte_size(html)})
      |> flush()

    blocks =
      final.blocks
      |> Enum.reverse()
      |> Enum.with_index()
      |> Enum.map(fn {block, i} ->
        finalize(block, i, stored_defs, {final.link_type, annotations})
      end)
      |> keep_stored(stored, taken_out)

    {blocks, Enum.reverse(final.outline)}
  end

  # The annotations the field declares, as `%{name => fields}`, or `:open`
  # when it declares none (no `blocks`, or `blocks` without annotations and
  # without a declared format). An open field keeps the link row and the
  # `link_dialect/2` rule it had before the declaration existed.
  defp declared_annotations(%{} = field) do
    case Barkpark.Content.PortableTextValidation.vocabulary(field) do
      %{annotations: %{} = annotations} -> annotations
      _ -> :open
    end
  end

  defp declared_annotations(_field), do: :open

  defp link_type(:open, stored, html), do: link_dialect(stored, html)
  defp link_type(annotations, _stored, _html), do: declared_link_type(annotations)

  # The type a bare `<a href>` becomes in a field that declares its
  # annotations: `link`, else `linkAnnotation`, else the first declared
  # annotation with an `href` or `url` field. `nil` when none can hold an
  # address: the link is dropped and its text kept.
  defp declared_link_type(annotations) do
    cond do
      is_map_key(annotations, "link") ->
        "link"

      is_map_key(annotations, "linkAnnotation") ->
        "linkAnnotation"

      true ->
        annotations
        |> Enum.sort()
        |> Enum.find_value(fn {name, fields} ->
          if Enum.any?(fields, &(&1["name"] in ["href", "url"])), do: name
        end)
    end
  end

  # The mark definition type a new link gets. A value whose stored links are
  # Sanity `linkAnnotation`s (the gyldendal.no twin) gets one too, so the site
  # that renders that type renders the new link; any other value gets `link`.
  # So does a value whose edit links to a document (`#internal:<id>`): that
  # link is a `linkAnnotation`, and its neighbours follow it.
  defp link_dialect(stored, html) do
    annotation? =
      String.contains?(html, ~s(href="#internal:)) or
        Enum.any?(stored, fn
          %{"markDefs" => defs} when is_list(defs) ->
            Enum.any?(defs, &match?(%{"_type" => "linkAnnotation"}, &1))

          _ ->
            false
        end)

    if annotation?, do: "linkAnnotation", else: "link"
  end

  # A rebuilt block whose HTML matches an unused stored block's is that block,
  # verbatim: the edit did not touch it.
  # A rebuilt block is the unused stored block whose own editor HTML is the
  # HTML it was read from, or else whose HTML it renders to. The first keeps a
  # block whose text the parser normalises (an empty paragraph, a leading line
  # break) when the author did not touch it. An empty block nothing matches
  # is dropped, as `from_html/1` drops it.
  #
  # The blocks kept in stored order are found as one line-up
  # (`PortableTextAlign`, the merge's), so a copy pasted above a block is the
  # new one and the block where the stored one sat keeps it (#28721 review):
  # `{:kept, block, i}`, the fixed points the pairing reads gaps between. A
  # block that matches a stored block out of that order was moved:
  # `{:moved, block, i}`, kept too, but not a fixed point (#28714 review S4).
  defp keep_stored(blocks, [], []),
    do: for({block, _src} <- blocks, not empty?(block), do: block)

  defp keep_stored(blocks, stored, taken_out),
    do: ParseMemo.around(fn -> keep(blocks, stored, taken_out) end)

  # A rebuilt block that is none of the stored ones may be one this page took
  # out and its undo put back (`TakenOut`): that block, verbatim, once.
  defp keep(blocks, stored, taken_out) do
    seen = Enum.map(stored, &seen/1)

    # A posted block is drawn only when its source matches no stored block
    # (`drawn/1`): a 50k-object block read from a stored one's HTML was drawn
    # for nothing (task-6a5c3e075299d4bc).
    posted =
      Enum.map(blocks, fn {block, src} ->
        {src && {normalize(src), drawn_list(block)}, {:draw, block}}
      end)

    fixed = posted |> line_up(seen) |> Map.new()
    stored_at = List.to_tuple(stored)
    start = {MapSet.new(Map.values(fixed)), lookup(seen)}
    gone_at = List.to_tuple(taken_out)
    gone = {MapSet.new(), taken_out |> Enum.map(&seen/1) |> lookup()}

    blocks
    |> Enum.zip(posted)
    |> Enum.with_index()
    |> Enum.map_reduce({start, gone}, fn {{{block, _src}, {src, html}}, p},
                                         {{used, index}, {back, gone} = put_back} ->
      with nil <- fixed[p],
           {nil, index} <- take(index, used, src, html) do
        case taken_out != [] && take(gone, back, src, html) do
          {i, gone} when is_integer(i) ->
            {{:back, elem(gone_at, i)}, {{used, index}, {MapSet.put(back, i), gone}}}

          _ ->
            {{:rebuilt, block}, {{used, index}, put_back}}
        end
      else
        {i, index} ->
          {{:moved, elem(stored_at, i), i}, {{MapSet.put(used, i), index}, put_back}}

        i ->
          {{:kept, elem(stored_at, i), i}, {{used, index}, put_back}}
      end
    end)
    |> elem(0)
    |> Enum.reject(&match?({:rebuilt, %{"_type" => "block", "children" => []}}, &1))
    |> adopt_keys(stored)
  end

  # What a posted block is matched on: a stored block's own HTML, its list
  # place, and its HTML drawn alone.
  defp seen(b) do
    html = to_html([b])
    frag = if Map.has_key?(b, "listItem"), do: fragment_html(b), else: html
    {{normalize(frag), drawn_list(b)}, html}
  end

  # A posted block is a stored one when it was read from that block's editor
  # HTML or renders to its HTML.
  defp same_block?({src, html}, {frag, stored_html}),
    do: (src != nil and src == frag) or drawn(html) == stored_html

  # A posted block's HTML, drawn once (`keep_stored/2` runs in a `ParseMemo`).
  defp drawn({:draw, block}), do: ParseMemo.parsed({:draw, block}, fn -> to_html([block]) end)

  # The line-up's table at most, rebuilt × stored blocks between the blocks
  # both lists start and end with (#28724 review B2: 10,000 against 10,000
  # took 1 GB).
  @max_line_up 250_000

  # `PortableTextAlign.pairs/3` over what lies between the blocks both lists
  # start and end with, which a typical save leaves almost all of. The start
  # is the line-up's own first choice; past the end of the shorter list the
  # line-up runs out. Past `@max_line_up`, each block takes the first unused
  # stored block it matches, as before the line-up, and is a fixed point
  # when that comes after the last one.
  defp line_up(posted, seen) do
    start = common(posted, seen)
    {posted, seen} = {Enum.drop(posted, start), Enum.drop(seen, start)}
    finish = common(Enum.reverse(posted), Enum.reverse(seen))
    {pn, sn} = {length(posted) - finish, length(seen) - finish}
    {posted, seen} = {Enum.take(posted, pn), Enum.take(seen, sn)}

    head = for k <- 0..(start - 1)//1, do: {k, k}
    tail = for k <- 0..(finish - 1)//1, do: {start + pn + k, start + sn + k}

    middle =
      if pn * sn > @max_line_up,
        do: in_order(posted, seen),
        else: PortableTextAlign.pairs(posted, seen, &same_block?/2)

    head ++ Enum.map(middle, fn {p, i} -> {start + p, start + i} end) ++ tail
  end

  defp common([a | as], [b | bs]), do: if(same_block?(a, b), do: 1 + common(as, bs), else: 0)
  defp common(_, _), do: 0

  defp in_order(posted, seen) do
    posted
    |> Enum.with_index()
    |> Enum.reduce({[], lookup(seen), MapSet.new(), -1}, fn {{src, html}, p},
                                                            {acc, index, used, last} ->
      case take(index, used, src, html) do
        {i, index} when is_integer(i) and i > last ->
          {[{p, i} | acc], index, MapSet.put(used, i), i}

        {_i, index} ->
          {acc, index, used, last}
      end
    end)
    |> elem(0)
    |> Enum.reverse()
  end

  # The stored blocks by what a posted block is matched on (`same_block?/2`),
  # each list in stored order.
  defp lookup(seen) do
    seen
    |> Enum.with_index()
    |> Enum.reverse()
    |> Enum.reduce(%{}, fn {{frag, html}, i}, acc ->
      acc |> Map.update({:src, frag}, [i], &[i | &1]) |> Map.update({:html, html}, [i], &[i | &1])
    end)
  end

  # The first unused stored block read from `src`, else the first whose HTML
  # is `html`, and the lookup with the used blocks before it dropped: `{index
  # or nil, lookup}`. The caller marks a block it takes used, and the next
  # walk drops it. The lookup is kept found or not: a block taken through one
  # list stays in the other, and identical blocks walked past every taken one
  # on each lookup (#28724 r2 review S1).
  defp take(index, used, src, html) do
    {i, index} = if src, do: first_unused(index, {:src, src}, used), else: {nil, index}
    if i, do: {i, index}, else: first_unused(index, {:html, drawn(html)}, used)
  end

  defp first_unused(index, key, used) do
    case Enum.drop_while(Map.get(index, key, []), &MapSet.member?(used, &1)) do
      [] -> {nil, Map.delete(index, key)}
      [i | _] = unused -> {i, Map.put(index, key, unused)}
    end
  end

  defp empty?(%{"_type" => "block", "children" => []}), do: true
  defp empty?(_), do: false

  # The HTML one stored block shows in the editor: a list item as its `<li>`.
  # A list item's own HTML is its `<li>` up to its text's end: a nested list
  # inside it belongs to the deeper items.
  defp fragment_html(%{"listItem" => _} = b), do: "<li>" <> spans_html(b)
  defp fragment_html(b), do: to_html([b])

  # Where a list item sits as the editor draws it: its list (`<ul>` or
  # `<ol>`) and its depth. A `<li>`'s own HTML does not say, so an item
  # indented or turned from bullet to number with its text untouched matched
  # the stored item and the change was not saved (task-be63132f2ec337c7).
  # Read as drawn, a stored value the editor shows the same way (a custom
  # `listItem` in a `<ul>`, a missing `level`) is still the stored item.
  defp drawn_list(%{"listItem" => _} = b), do: {list_kind(b), item_level(b)}
  defp drawn_list(_b), do: nil

  # A browser serialises a `"` in text as is and a no-break space as
  # `&nbsp;`; `escape/1` writes `&quot;` and the character itself.
  defp normalize(html) do
    html
    |> String.replace("&quot;", "\"")
    |> String.replace("&nbsp;", "\u00A0")
    |> then(fn
      "<li>" <> _ = li -> String.replace_suffix(li, "</li>", "")
      other -> other
    end)
  end

  # An edited block takes the `_key` of the stored text block it replaces
  # (`PortableTextPairing`: by its place between kept blocks, or by its words
  # beside an insert) when no kept block holds that key, so editing a word
  # does not rekey its paragraph. Anything else keeps the key `from_html/1`
  # gave it, unless another block of the save holds it.
  defp adopt_keys(kept, stored) do
    taken =
      for {kind, %{"_key" => k}, _i} when kind in [:kept, :moved] <- kept,
          into: MapSet.new(),
          do: k

    taken = for {:back, %{"_key" => k}} <- kept, into: taken, do: k

    pairs = PortableTextPairing.pairs(kept, stored)

    {blocks, _taken} =
      kept
      |> Enum.with_index()
      |> Enum.map_reduce(taken, fn
        {{kind, block, _i}, _p}, taken when kind in [:kept, :moved] ->
          {{:fixed, block}, taken}

        {{:back, block}, _p}, taken ->
          {{:fixed, block}, taken}

        {{:rebuilt, block}, p}, taken ->
          with j when is_integer(j) <- pairs[p],
               %{"_key" => k} = old <- Enum.at(stored, j),
               false <- MapSet.member?(taken, k) do
            {{:fixed, adopt(block, old)}, MapSet.put(taken, k)}
          else
            _ -> {{:unpaired, block}, taken}
          end
      end)

    # A block kept twice (a value stored with one key on two blocks) holds
    # that key once: the later one is unpaired.
    {blocks, held} =
      Enum.map_reduce(blocks, MapSet.new(), fn
        {:fixed, %{"_key" => k} = block}, held when is_binary(k) ->
          if MapSet.member?(held, k),
            do: {{:unpaired, block}, held},
            else: {{:fixed, block}, MapSet.put(held, k)}

        other, held ->
          {other, held}
      end)

    stored_keys = for %{"_key" => k} when is_binary(k) <- stored, into: MapSet.new(), do: k

    # Every key once in a save. An unpaired block whose key a block kept or
    # paired holds, or one earlier in this save, gets a fresh key: a copied
    # object box comes back with its stored block's key (#28714 r2 review),
    # and the box the post kept keeps it. A text block's position key (`b0`…)
    # is fresh too when a stored block holds it: a value first saved here
    # carries position keys, so an insert at the top would share `b0` with
    # the edited block that kept it (#28714 review).
    blocks
    |> Enum.map_reduce(held, fn
      {:unpaired, %{"_key" => k} = block}, used when is_binary(k) ->
        clash? =
          MapSet.member?(used, k) or
            (block["_type"] == "block" and MapSet.member?(stored_keys, k))

        k = if clash?, do: fresh_block_key(k, 1, used, stored_keys), else: k
        {%{block | "_key" => k}, MapSet.put(used, k)}

      {_kind, block}, used ->
        {block, used}
    end)
    |> elem(0)
  end

  defp fresh_block_key(key, n, used, stored_keys) do
    k = "#{key}n#{n}"

    if MapSet.member?(used, k) or MapSet.member?(stored_keys, k),
      do: fresh_block_key(key, n + 1, used, stored_keys),
      else: k
  end

  # The fields the editor draws, as TanStack's pt-value.ts `MANAGED`: an
  # edited block takes them from the editor and keeps every other stored
  # field (`mergeText`, task-9e958e1739c7ce9b).
  @managed ~w(_type _key children markDefs style listItem level)

  # An edited block read against the stored block it replaces
  # (task-74ef03a381b961ce). It takes the stored `_key`, and each span the
  # `_key` of the stored span it matches (`match_spans/2`), so only a span the
  # edit added gets a new key. A matched span keeps the stored text's
  # whitespace characters where the edit left the text as it was
  # (`keep_whitespace/2`), the stored order of its marks when the set is the
  # same, and any field the stored span carries beside them.
  defp adopt(block, %{"_key" => key} = old) do
    old_children = old["children"] || []
    stored_spans = for %{"_type" => "span", "_key" => k} = s <- old_children, is_binary(k), do: s
    children = block["children"] || []
    matches = match_spans(children, stored_spans)

    used =
      for %{"_key" => k} <- old_children ++ children,
          is_binary(k),
          into: MapSet.new(),
          do: k

    {children, _used} =
      children
      |> Enum.with_index()
      |> Enum.map_reduce(used, fn
        {%{"_type" => "span"} = span, i}, used ->
          case Map.get(matches, i) do
            nil ->
              k = fresh_span_key(key, i, used)
              {%{span | "_key" => k}, MapSet.put(used, k)}

            si ->
              {keep_span(span, Enum.at(stored_spans, si)), used}
          end

        {child, _i}, used ->
          {child, used}
      end)

    old
    |> Map.drop(@managed)
    |> Map.merge(%{block | "_key" => key, "children" => children})
    |> keep_list(old)
  end

  # A list item the editor draws as stored keeps the stored `listItem` and
  # `level`: a custom kind (`check`) is drawn as a bullet, and a missing level
  # as 1, so the editor's own reading is not a change.
  defp keep_list(%{"listItem" => _} = block, %{"listItem" => _} = old) do
    block =
      if list_kind(block) == list_kind(old),
        do: Map.put(block, "listItem", old["listItem"]),
        else: block

    cond do
      item_level(block) != item_level(old) -> block
      Map.has_key?(old, "level") -> Map.put(block, "level", old["level"])
      true -> Map.delete(block, "level")
    end
  end

  # A block with no list keeps the stored `level` of a stored block with
  # none: the drawing has no level outside a list, so the editor's reading
  # left it out, not the person (task-7654a6a1eb157d03).
  defp keep_list(block, %{"level" => level} = old)
       when not is_map_key(block, "listItem") and not is_map_key(old, "listItem"),
       do: Map.put(block, "level", level)

  defp keep_list(block, _old), do: block

  defp keep_span(span, stored) do
    marks =
      if Enum.sort(span["marks"]) == Enum.sort(stored["marks"] || []),
        do: stored["marks"],
        else: span["marks"]

    Map.merge(stored, %{
      "_type" => "span",
      "text" => keep_whitespace(span["text"], stored["text"]),
      "marks" => marks
    })
  end

  defp fresh_span_key(key, n, used) do
    k = "#{key}s#{n}"
    if MapSet.member?(used, k), do: fresh_span_key(key, n + 1, used), else: k
  end

  # Which stored span each rebuilt span is, as `%{child index => stored span
  # index}`. Three passes, each over the spans the earlier ones left:
  #
  #   1. the same text and the same marks: the span is untouched;
  #   2. the same marks at the same place, either the same span position or
  #      the stored span after the one the previous span matched: its text was
  #      edited;
  #   3. the same text: its marks were changed.
  #
  # A span no pass matches is new, as the parts of a split span are.
  defp match_spans(children, stored) do
    spans = for {%{"_type" => "span"} = s, i} <- Enum.with_index(children), do: {i, s}
    stored = Enum.with_index(stored)

    {matches, used} =
      match_pass(spans, stored, {%{}, MapSet.new()}, fn s, o ->
        same_text?(s, o) and same_marks?(s, o)
      end)

    {matches, used} =
      spans
      |> Enum.with_index()
      |> Enum.reduce({matches, used}, fn {{i, s}, j}, {matches, used} ->
        prev = spans |> Enum.take(j) |> Enum.reverse() |> Enum.find_value(&matches[elem(&1, 0)])

        candidates = Enum.reject([prev && prev + 1, j], &is_nil/1)

        pick =
          not Map.has_key?(matches, i) &&
            Enum.find(candidates, fn si ->
              not MapSet.member?(used, si) and
                match?({_, _}, Enum.at(stored, si)) and
                same_marks?(s, stored |> Enum.at(si) |> elem(0))
            end)

        if pick, do: {Map.put(matches, i, pick), MapSet.put(used, pick)}, else: {matches, used}
      end)

    {matches, _used} = match_pass(spans, stored, {matches, used}, &same_text?/2)
    matches
  end

  defp match_pass(spans, stored, acc, same?) do
    Enum.reduce(spans, acc, fn {i, s}, {matches, used} = acc ->
      found =
        not Map.has_key?(matches, i) &&
          Enum.find(stored, fn {o, si} -> not MapSet.member?(used, si) and same?.(s, o) end)

      case found do
        {_o, si} -> {Map.put(matches, i, si), MapSet.put(used, si)}
        _ -> acc
      end
    end)
  end

  defp same_text?(s, o), do: fold_space(s["text"]) == fold_space(o["text"])
  defp same_marks?(s, o), do: Enum.sort(s["marks"] || []) == Enum.sort(o["marks"] || [])

  # A browser may write a stored space as a no-break space, or the reverse, so
  # the two are the same character when a span is matched.
  defp fold_space(text) when is_binary(text), do: String.replace(text, "\u00A0", " ")
  defp fold_space(_), do: nil

  # The edited text with the stored characters put back where the two agree
  # but for a space the browser swapped: the common start and the common end.
  # Only the part the edit changed is read from the HTML.
  defp keep_whitespace(text, stored) when is_binary(text) and is_binary(stored) do
    if fold_space(text) == fold_space(stored) do
      stored
    else
      new = String.graphemes(text)
      old = String.graphemes(stored)
      head = common_length(new, old)
      max_tail = min(length(new), length(old)) - head
      tail = min(common_length(Enum.reverse(new), Enum.reverse(old)), max_tail)

      Enum.join(
        Enum.take(old, head) ++
          Enum.slice(new, head, length(new) - head - tail) ++
          Enum.take(old, -tail)
      )
    end
  end

  defp keep_whitespace(text, _stored), do: text

  defp common_length(a, b) do
    a
    |> Enum.zip(b)
    |> Enum.take_while(fn {x, y} -> fold_space(x) == fold_space(y) end)
    |> length()
  end

  # Inside a custom block's `<div data-pt-block>` only nested divs are
  # counted, to find its close; its label is not text.
  defp step([_, close, tag | _], %{block_skip: n} = state) when n > 0 and tag != "" do
    case {close, String.downcase(tag)} do
      {"", "div"} -> %{state | block_skip: n + 1}
      {"/", "div"} when n == 1 -> close_block_object(%{state | block_skip: 0})
      {"/", "div"} -> %{state | block_skip: n - 1}
      _ -> state
    end
  end

  defp step([_, close, tag | rest], state) when tag != "" do
    attrs = Enum.at(rest, 0, "")
    tag = String.downcase(tag)

    case {close, tag} do
      {"", "div"} when is_binary(attrs) and attrs != "" ->
        case attr(attrs, "data-pt-block") do
          nil -> start_block(flush(state), "normal", nil, 0)
          key -> open_block_object(state, key)
        end

      {"", "br"} ->
        add_text(state, "\n")

      {"", t} when t in ["ul", "ol"] ->
        %{flush(state) | lists: [t | state.lists]}

      {"/", t} when t in ["ul", "ol"] ->
        %{flush(state) | lists: Enum.drop(state.lists, 1)}

      {"", "li"} ->
        start_block(flush(state), "normal", list_item(state.lists), length(state.lists))

      {"/", "li"} ->
        flush(state)

      {"", t} when is_map_key(@block_styles, t) ->
        start_block(flush(state), @block_styles[t], nil, 0)

      {"/", t} when is_map_key(@block_styles, t) ->
        flush(state)

      {"", t} when is_map_key(@decorators, t) ->
        %{state | marks: state.marks ++ [@decorators[t]]}

      {"/", t} when is_map_key(@decorators, t) ->
        %{state | marks: drop_last(state.marks, @decorators[t])}

      {"", "a"} ->
        open_link(state, attrs)

      {"/", "a"} ->
        %{state | marks: drop_last(state.marks, {:link, nil, nil})}

      {"", "span"} ->
        open_span(state, attrs)

      {"/", "span"} ->
        close_span(state)

      _ ->
        state
    end
  end

  defp step([_, _, _, _, text | _], %{skip: 0, block_skip: 0} = state) when text != "",
    do: add_text(state, decode(text))

  defp step([_, "", "", "", "", "<"], %{skip: 0, block_skip: 0} = state),
    do: add_text(state, "<")

  defp step(_, state), do: state

  defp list_item(["ol" | _]), do: "number"
  defp list_item(["ul" | _]), do: "bullet"
  defp list_item(_), do: nil

  # A custom block: the stored block with that `_key` takes its place in the
  # list, and its label is skipped. An unknown or forged key adds nothing.
  defp open_block_object(state, key) do
    state = flush(state)

    blocks =
      case Map.get(state.stored_blocks, key) do
        [_ | _] = held -> [{:block_object, held, key, state.at} | state.blocks]
        nil -> state.blocks
      end

    %{state | blocks: blocks, block_skip: 1, outline: [{:box, key} | state.outline]}
  end

  defp close_block_object(%{blocks: [{:block_object, held, key, from} | rest]} = state) do
    {object, held} = box(held, binary_part(state.html, from, state.till - from))

    %{
      state
      | blocks: [{:block_object, object} | rest],
        stored_blocks: Map.put(state.stored_blocks, key, held)
    }
  end

  defp close_block_object(state), do: state

  # The block a box names, and the ones its key still names. Two stored
  # blocks of one key: the one the box draws, else the first no box took. By
  # the key alone, each box was the last of them, and an edit elsewhere in
  # the text lost the first (task-b053fb1c828b5f2c). A copy of the only one is
  # that one again.
  defp box([object], _src), do: {object, [object]}

  defp box([first | _] = held, src) do
    object = Enum.find(held, first, &(normalize(block_html(&1)) == normalize(src)))
    {object, List.delete(held, object)}
  end

  defp start_block(state, style, list_item, level) do
    cur = %{
      style: style,
      list_item: list_item,
      level: level,
      spans: [],
      link_defs: [],
      from: state.at
    }

    %{state | cur: cur}
  end

  defp open_link(state, attrs) do
    href =
      case Regex.run(~r/href\s*=\s*("([^"]*)"|'([^']*)'|([^\s>]+))/i, attrs) do
        [_, _, dq] -> dq
        [_, _, "", sq] -> sq
        [_, _, "", "", bare] -> bare
        _ -> nil
      end

    href = decode(href || "")

    extra = link_extra(attrs)

    # An address the allowlist refuses (`LinkHref`) is not linked: the words
    # stay, without the mark (task-e1584dc1f1516991).
    mark =
      if drawable_href?(href),
        do: link_mark(attrs, href, extra),
        else: {:link, :refused, nil}

    %{state | marks: state.marks ++ [mark]}
  end

  # An empty address is drawn and read as before.
  defp drawable_href?(href), do: href == "" or LinkHref.allowed?(href)

  defp link_mark(attrs, href, extra) do
    case attr(attrs, "data-pt-def") do
      nil -> {:link, href, extra}
      key -> {:link_def, key, href, extra}
    end
  end

  # A `data-pt-mark` span is a stored decorator, a `data-pt-def` span a stored
  # mark definition; any other span is styling and carries no mark.
  # An inline object span: the stored object becomes a child of the current
  # block, and its label text is skipped up to the span's close.
  # With no stored objects no attribute can name one (`stored_object/2`):
  # the span is read as a plain one without reading its JSON. A post read
  # against no stored value (the coerce of a whole post) skipped nothing
  # else (task-6a5c3e075299d4bc).
  defp open_span(%{skip: 0, objects: objects} = state, attrs) when map_size(objects) == 0,
    do: open_mark_span(state, attrs)

  defp open_span(%{skip: 0} = state, attrs) do
    case attr(attrs, "data-pt-object") do
      nil ->
        open_mark_span(state, attrs)

      json ->
        case stored_object(json, state.objects) do
          {:ok, object} ->
            state = if state.cur, do: state, else: start_block(state, "normal", nil, 0)
            cur = %{state.cur | spans: [%{object: object} | state.cur.spans]}
            %{state | cur: cur, skip: 1, spans: [:object | state.spans]}

          _ ->
            open_mark_span(state, attrs)
        end
    end
  end

  defp open_span(state, _attrs),
    do: %{state | skip: state.skip + 1, spans: [:object | state.spans]}

  # Only the `_key` is read from the client's attribute; the object is the
  # stored one with that key. An unknown or forged key is `:error`, so the span
  # falls through to a plain one and its label stays as text.
  defp stored_object(json, objects) do
    with {:ok, %{"_key" => k}} when is_binary(k) <- Jason.decode(json),
         %{} = object <- Map.get(objects, k) do
      {:ok, object}
    else
      _ -> :error
    end
  end

  defp open_mark_span(state, attrs) do
    mark =
      cond do
        name = attr(attrs, "data-pt-mark") -> name
        key = attr(attrs, "data-pt-def") -> {:def, key}
        true -> nil
      end

    marks = if mark, do: state.marks ++ [mark], else: state.marks
    %{state | marks: marks, spans: [mark | state.spans]}
  end

  defp close_span(%{spans: [:object | rest]} = state),
    do: %{state | spans: rest, skip: max(state.skip - 1, 0)}

  defp close_span(%{spans: [nil | rest]} = state), do: %{state | spans: rest}

  defp close_span(%{spans: [mark | rest]} = state),
    do: %{state | marks: drop_last(state.marks, mark), spans: rest}

  defp close_span(state), do: state

  # Each attribute's pattern is compiled once, here: built in the call, it
  # was compiled for every tag, 13 times per inline object of a post
  # (task-6a5c3e075299d4bc).
  for name <- ~w(data-link-kind data-pt-block data-pt-def data-pt-mark data-pt-object) do
    defp attr_re(unquote(name)),
      do: unquote(Macro.escape(Regex.compile!(name <> ~S{\s*=\s*("([^"]*)"|'([^']*)')}, "i")))
  end

  for name <- ~w(data-file-name data-link-params data-new-tab) do
    defp present_re(unquote(name)),
      do:
        unquote(
          Macro.escape(
            Regex.compile!(~S"(?:^|\s)" <> name <> ~S{\s*=\s*("([^"]*)"|'([^']*)')}, "i")
          )
        )
  end

  defp attr(attrs, name) do
    case Regex.run(attr_re(name), attrs) do
      [_, _, dq] when dq != "" -> decode(dq)
      [_, _, "", sq] when sq != "" -> decode(sq)
      _ -> nil
    end
  end

  # Like `attr/2`, but an attribute set to "" reads as "" and only a missing
  # one as nil: an empty `data-link-params` clears the stored parameters.
  defp attr_present(attrs, name) do
    case Regex.run(present_re(name), attrs) do
      [_, _, dq] -> decode(dq)
      [_, _, "", sq] -> decode(sq)
      _ -> nil
    end
  end

  # The link fields the editor's link row sets beside the address
  # (task-025d7af119d6f0b8): a file link (`data-link-kind="dam"` and
  # `data-file-name`), the query parameters of a document link
  # (`data-link-params`) and the new-tab switch (`data-new-tab`). A missing
  # attribute leaves the stored field as it is.
  defp link_extra(attrs) do
    %{
      kind: attr(attrs, "data-link-kind"),
      file_name: attr_present(attrs, "data-file-name"),
      params: attr_present(attrs, "data-link-params"),
      new_tab:
        case attr_present(attrs, "data-new-tab") do
          nil -> nil
          v -> v == "true"
        end
    }
  end

  defp drop_last(marks, {:link, _, _}) do
    case Enum.find_index(
           Enum.reverse(marks),
           &(match?({:link, _, _}, &1) or match?({:link_def, _, _, _}, &1))
         ) do
      nil -> marks
      i -> List.delete_at(marks, length(marks) - 1 - i)
    end
  end

  defp drop_last(marks, mark) do
    case Enum.find_index(Enum.reverse(marks), &(&1 == mark)) do
      nil -> marks
      i -> List.delete_at(marks, length(marks) - 1 - i)
    end
  end

  defp add_text(%{cur: nil} = state, text) do
    if String.trim(text) == "" and text != "\n",
      do: state,
      else: add_text(start_block(state, "normal", nil, 0), text)
  end

  defp add_text(%{cur: cur} = state, text) do
    marks = Enum.uniq(state.marks)

    case cur.spans do
      [%{marks: ^marks, text: prev} = last | rest] ->
        %{state | cur: %{cur | spans: [%{last | text: prev <> text} | rest]}}

      spans ->
        %{state | cur: %{cur | spans: [%{marks: marks, text: text} | spans]}}
    end
  end

  defp flush(%{cur: nil} = state), do: state

  # An empty block is kept only while editing a stored value, so
  # `keep_stored/2` can match it to a stored empty paragraph.
  defp flush(%{cur: cur} = state) do
    text = cur.spans |> Enum.map_join(&Map.get(&1, :text, "")) |> String.trim()
    has_object = Enum.any?(cur.spans, &Map.has_key?(&1, :object))
    cur = Map.put(cur, :src, block_src(state, cur.from))

    words? = text != "" or has_object
    state = %{state | outline: [if(words?, do: :text, else: :empty) | state.outline]}

    cond do
      words? -> %{state | cur: nil, blocks: [cur | state.blocks]}
      state.keep_empty -> %{state | cur: nil, blocks: [cur | state.blocks]}
      true -> %{state | cur: nil}
    end
  end

  # The HTML a block was read from: up to and including the closing tag that
  # ends it, or up to the tag that starts the next block.
  defp block_src(%{html: html, at: at, till: till}, from) do
    to = if at < byte_size(html) and binary_part(html, at, 2) == "</", do: till, else: at
    if to > from, do: binary_part(html, from, to - from), else: ""
  end

  defp finalize({:block_object, object}, _i, _stored_defs, _links), do: {object, nil}

  # A box the HTML never closes.
  defp finalize({:block_object, [object | _], _key, _from}, _i, _stored_defs, _links),
    do: {object, nil}

  defp finalize(cur, i, stored_defs, {link_type, annotations}) do
    key = "b#{i}"
    spans = cur.spans |> Enum.reverse() |> trim_edges()

    {children, defs} =
      spans
      |> Enum.with_index()
      |> Enum.map_reduce([], fn
        {%{object: object}, _j}, defs ->
          {object, defs}

        {span, j}, defs ->
          {marks, defs} =
            Enum.map_reduce(span.marks, defs, fn
              {:link, :refused, _extra}, defs ->
                {nil, defs}

              {:link, href, extra}, defs ->
                new_link(key, href, extra, defs, link_type, annotations)

              # In a field that declares its annotations, the annotation
              # dialog edits a mark definition, never the link's HTML: the
              # stored def is kept as it is.
              {:link_def, k, _href, _extra}, defs when is_map(annotations) ->
                cond do
                  Enum.any?(defs, &(&1["_key"] == k)) -> {k, defs}
                  def = stored_defs[k] -> {k, defs ++ [def]}
                  true -> {nil, defs}
                end

              {:link_def, k, href, extra}, defs ->
                cond do
                  Enum.any?(defs, &(&1["_key"] == k)) ->
                    {k, defs}

                  def = stored_defs[k] ->
                    extra = carried_params(extra, def, href)
                    {k, defs ++ [def |> edited_link_def(href, extra) |> with_link_extra(extra)]}

                  true ->
                    new_link(key, href, extra, defs, link_type, annotations)
                end

              {:def, k}, defs ->
                cond do
                  Enum.any?(defs, &(&1["_key"] == k)) -> {k, defs}
                  def = stored_defs[k] -> {k, defs ++ [def]}
                  true -> {nil, defs}
                end

              mark, defs ->
                {mark, defs}
            end)

          marks = Enum.reject(marks, &is_nil/1)

          {%{"_type" => "span", "_key" => "#{key}s#{j}", "text" => span.text, "marks" => marks},
           defs}
      end)

    base = %{
      "_type" => "block",
      "_key" => key,
      "style" => cur.style,
      "markDefs" => defs,
      "children" => children
    }

    block =
      case cur.list_item do
        nil -> base
        item -> Map.merge(base, %{"listItem" => item, "level" => max(cur.level, 1)})
      end

    {block, cur[:src]}
  end

  # A field that declares its annotations and none can hold an address: the
  # link's text is kept without a mark.
  defp new_link(_key, _href, _extra, defs, nil, %{}), do: {nil, defs}

  defp new_link(key, href, extra, defs, link_type, annotations) do
    # A document link and a file link have no `link` form: each is a
    # `linkAnnotation` in any value whose annotations are not declared.
    link_type =
      if annotations == :open and (internal_href?(href) or dam?(extra)),
        do: "linkAnnotation",
        else: link_type

    candidate =
      case annotations do
        :open ->
          link_type |> new_link_def("", href, extra) |> with_link_extra(extra)

        %{} ->
          declared_link_def(link_type, Map.get(annotations, link_type, []), href, extra)
      end

    same = Map.delete(candidate, "_key")

    case Enum.find(defs, &(Map.delete(&1, "_key") == same)) do
      %{"_key" => k} ->
        {k, defs}

      nil ->
        k = free_key(key, defs)
        {k, defs ++ [Map.put(candidate, "_key", k)]}
    end
  end

  # A new link in a field that declares its annotations, shaped by the
  # declared fields: an `href` field holds the address (Sanity's `link`); a
  # `url` or `internalLink` field takes the `linkAnnotation` target fields.
  # A declared type with no fields is Sanity's default `link` (`href`).
  defp declared_link_def(type, fields, href, extra) do
    names = Enum.map(fields, & &1["name"])

    cond do
      "href" in names or names == [] ->
        %{"_type" => type, "_key" => "", "href" => href}

      Enum.any?(names, &(&1 in ["url", "internalLink", "email", "damFileUrl"])) ->
        %{"_type" => type, "_key" => ""}
        |> Map.merge(annotation_target(href, extra))
        |> Map.take(["_type", "_key" | names])

      true ->
        %{"_type" => type, "_key" => ""}
    end
  end

  defp new_link_def("linkAnnotation", k, href, extra),
    do: Map.merge(%{"_type" => "linkAnnotation", "_key" => k}, annotation_target(href, extra))

  defp new_link_def(_link, k, href, _extra), do: %{"_type" => "link", "_key" => k, "href" => href}

  # A stored link whose target the editor did not change is kept as stored.
  # A changed target replaces the target fields and keeps the rest
  # (`openInNewTab`). A file link that keeps its address but becomes an
  # address link, or the reverse, is a changed target.
  defp edited_link_def(%{"_type" => "linkAnnotation"} = def, href, extra) do
    same_kind? = def["linkType"] == "dam" == dam?(extra)

    if link_def_href(def) == href and same_kind? do
      def
    else
      def
      |> Map.drop(
        ~w(linkType url href email internalLink linkParams damFileUrl damFileName isExternal isMailto)
      )
      |> Map.merge(annotation_target(href, extra))
    end
  end

  defp edited_link_def(%{"_type" => "link"} = def, href, _extra), do: Map.put(def, "href", href)
  defp edited_link_def(def, _href, _extra), do: def

  # The parameters of a list page go with its target: a link given another
  # document drops the parameters it still carries from the old one. New
  # parameters set with the new target stay.
  defp carried_params(%{params: p} = extra, %{"linkParams" => p} = def, href) do
    if link_def_href(def) == href, do: extra, else: %{extra | params: nil}
  end

  defp carried_params(extra, _def, _href), do: extra

  defp dam?(%{kind: "dam"}), do: true
  defp dam?(_extra), do: false

  # The fields the link row sets beside the target (task-025d7af119d6f0b8).
  # Only a `linkAnnotation` has them. The file name belongs to a file link and
  # the parameters to a document link; an empty value removes the field.
  defp with_link_extra(%{"_type" => "linkAnnotation"} = def, extra) do
    def
    |> put_link_field("damFileName", def["linkType"] == "dam", extra.file_name)
    |> put_link_field("linkParams", link_kind(def) == "internal", extra.params)
    |> then(fn d ->
      if is_boolean(extra.new_tab), do: Map.put(d, "openInNewTab", extra.new_tab), else: d
    end)
  end

  defp with_link_extra(def, _extra), do: def

  defp put_link_field(def, _name, _applies?, nil), do: def
  defp put_link_field(def, _name, false, _value), do: def
  defp put_link_field(def, name, true, ""), do: Map.delete(def, name)
  defp put_link_field(def, name, true, value), do: Map.put(def, name, value)

  # A file link (the link row's File kind, `data-link-kind="dam"`) keeps its
  # address in `damFileUrl`, the shape the twin's Sanity bodies store.
  defp annotation_target(href, extra) do
    if dam?(extra),
      do: %{"linkType" => "dam", "damFileUrl" => href},
      else: annotation_target(href)
  end

  defp annotation_target("mailto:" <> email), do: %{"linkType" => "email", "email" => email}

  # A link to a document (the editor's `#internal:<id>`, chosen with the link
  # row's document picker) is the shape the twin's Sanity bodies store and its
  # site renders: `linkType: internal` and an `internalLink` reference
  # (task-088575052b459f3e).
  defp annotation_target("#internal:" <> id = href) do
    if internal_href?(href),
      do: %{"linkType" => "internal", "internalLink" => %{"_type" => "reference", "_ref" => id}},
      else: %{"linkType" => "external", "url" => href}
  end

  defp annotation_target(href), do: %{"linkType" => "external", "url" => href}

  defp internal_href?("#internal:" <> id), do: Regex.match?(~r/\A[^\s"'<>]+\z/, id)
  defp internal_href?(_href), do: false

  # The address a link mark definition shows in the editor. A Sanity
  # `linkAnnotation` keeps its target in one of four fields by `linkType`; an
  # internal link names a document, shown as `#internal:<id>`.
  defp link_def_href(%{"_type" => "link", "href" => href}) when is_binary(href), do: href

  defp link_def_href(%{"_type" => "linkAnnotation"} = def) do
    cond do
      def["linkType"] == "email" or def["isMailto"] == true ->
        if is_binary(def["email"]), do: "mailto:" <> def["email"], else: nil

      def["linkType"] == "dam" ->
        def["damFileUrl"]

      match?(%{"_ref" => ref} when is_binary(ref), def["internalLink"]) and
          def["linkType"] in [nil, "internal"] ->
        "#internal:" <> def["internalLink"]["_ref"]

      is_binary(def["url"]) ->
        def["url"]

      is_binary(def["href"]) ->
        def["href"]

      true ->
        nil
    end
  end

  defp link_def_href(_def), do: nil

  defp free_key(key, defs, n \\ 0) do
    k = "#{key}m#{n}"
    if Enum.any?(defs, &(&1["_key"] == k)), do: free_key(key, defs, n + 1), else: k
  end

  # Leading/trailing whitespace of a block is markup, not text.
  defp trim_edges([]), do: []

  defp trim_edges(spans) do
    spans
    |> List.update_at(0, &trim_span(&1, :leading))
    |> List.update_at(-1, &trim_span(&1, :trailing))
    |> Enum.reject(&(Map.get(&1, :text) == ""))
  end

  # Only the whitespace HTML markup uses is trimmed: a no-break space or any
  # other Unicode space at the edge of a block is text (task-74ef03a381b961ce).
  defp trim_span(%{text: text} = span, :leading),
    do: %{span | text: String.replace(text, ~r/\A[ \t\r\n\f]+/, "")}

  defp trim_span(%{text: text} = span, :trailing),
    do: %{span | text: String.replace(text, ~r/[ \t\r\n\f]+\z/, "")}

  defp trim_span(object, _side), do: object

  # Every entity starts with "&": a text with none is as it is.
  defp decode(text) do
    if :binary.match(text, "&") == :nomatch, do: text, else: entities(text)
  end

  # One pass over the text's "&"s. As the replaces it stands for, in the
  # same order: an entity holds no "&", and "&amp;" is read last, so
  # "&amp;lt;" is "&lt;" (task-6a5c3e075299d4bc: eight passes over each
  # inline object's JSON were a fifth of a large post's save).
  defp entities(text) do
    [head | rest] = :binary.split(text, "&", [:global])
    IO.iodata_to_binary([head | Enum.map(rest, &entity/1)])
  end

  for {name, char} <- [
        {"nbsp;", "\u00A0"},
        {"#160;", "\u00A0"},
        {"#xA0;", "\u00A0"},
        {"#xa0;", "\u00A0"},
        {"lt;", "<"},
        {"gt;", ">"},
        {"quot;", "\""},
        {"#39;", "'"},
        {"#x27;", "'"},
        {"amp;", "&"}
      ] do
    defp entity(unquote(name) <> rest), do: [unquote(char), rest]
  end

  defp entity(rest), do: ["&", rest]

  # ── blocks → HTML ────────────────────────────────────────────────────────

  @doc "Render Portable Text blocks as the editor's HTML."
  @spec to_html([map()]) :: String.t()
  def to_html(blocks) when is_list(blocks) do
    blocks
    |> Enum.chunk_by(&(list_kind(&1) != nil))
    |> Enum.map_join(fn
      [first | _] = group ->
        if list_kind(first),
          do: lists_html(group, 1),
          else: Enum.map_join(group, &drawn_block/1)
    end)
  end

  # List items nest by `level`: an item deeper than the one before it goes in
  # a `<ul>`/`<ol>` inside that item's `<li>`, which `from_html/2` reads back as
  # the same level (its depth in open lists). A run of one kind is one list.
  defp lists_html(items, level) do
    items
    |> split_items(level)
    |> Enum.chunk_by(fn {item, kids} -> list_kind(item || hd(kids)) end)
    |> Enum.map_join(fn [{item, kids} | _] = run ->
      kind = list_kind(item || hd(kids))

      "<#{kind}>" <>
        Enum.map_join(run, fn {item, kids} ->
          "<li>" <>
            if(item, do: spans_html(item), else: "") <>
            if(kids == [], do: "", else: lists_html(kids, level + 1)) <> "</li>"
        end) <> "</#{kind}>"
    end)
  end

  # `[{item, deeper_items}]` at this level. An item deeper than the level with
  # no item above it gets an empty `<li>` to hang from (`item` nil).
  defp split_items(items, level) do
    items
    |> Enum.reduce([], fn b, acc ->
      cond do
        item_level(b) <= level ->
          [{b, []} | acc]

        acc == [] ->
          [{nil, [b]}]

        true ->
          [{item, kids} | rest] = acc
          [{item, kids ++ [b]} | rest]
      end
    end)
    |> Enum.reverse()
  end

  defp item_level(%{"level" => n}) when is_integer(n) and n > 0, do: n
  defp item_level(_), do: 1

  defp list_kind(%{"listItem" => "number"}), do: "ol"
  defp list_kind(%{"listItem" => _}), do: "ul"
  defp list_kind(_), do: nil

  # A text block drawn once per save (`ParseMemo`): the save draws the
  # stored value for the form's image and for each block's match, and the
  # posted block a stored one was read from, the same block again
  # (task-6a5c3e075299d4bc).
  defp drawn_block(%{"_type" => "block"} = b),
    do: ParseMemo.parsed({:html, b}, fn -> large_block_html(b) end)

  defp drawn_block(b), do: block_html(b)

  # The process keeps the HTML of its last large block, one at most. An
  # editor page draws a 50k-object block for each autosave's compare and again
  # for the render after it, the same block when the edit was elsewhere
  # (10M reductions a time, task-b053fb1c828b5f2c).
  @large_html 100_000
  @last_large {__MODULE__, :last_large_block}

  defp large_block_html(b) do
    case Process.get(@last_large) do
      {^b, html} ->
        html

      _ ->
        html = block_html(b)
        if byte_size(html) > @large_html, do: Process.put(@last_large, {b, html})
        html
    end
  end

  defp block_html(%{"_type" => "block"} = b) do
    tag =
      case b["style"] do
        "h" <> n when n in ~w(1 2 3 4 5 6) -> "h" <> n
        "blockquote" -> "blockquote"
        _ -> "p"
      end

    "<#{tag}>" <> spans_html(b) <> "</#{tag}>"
  end

  # A custom block (a `mediaModule`, a `quote`) shows as an inert labelled box
  # naming its `_key`; `from_html/2` puts the stored block back in its place.
  defp block_html(%{"_type" => type, "_key" => key} = object)
       when is_binary(type) and is_binary(key) do
    ~s(<div data-pt-block="#{escape(key)}" data-pt-type="#{escape(type)}" ) <>
      ~s(class="bp-pt-block" contenteditable="false">) <>
      ~s(<strong>#{escape(type)}</strong>) <>
      case block_summary(object) do
        nil -> ""
        text -> " " <> escape(text)
      end <> "</div>"
  end

  defp block_html(_), do: ""

  @summary_keys ~w(title heading label quote text bodyText caption alt name anchorId url)

  # A short readable summary of a custom block: its first text field, at the
  # top level or one level down (an image's caption), else how many items a
  # list field holds.
  defp block_summary(object) do
    nested = for {_k, %{} = v} <- Enum.sort(object), do: v

    text =
      Enum.find_value([object | nested], fn map ->
        Enum.find_value(@summary_keys, fn k ->
          case map[k] do
            v when is_binary(v) -> if String.trim(v) != "", do: truncate(v), else: nil
            _ -> nil
          end
        end)
      end)

    text ||
      Enum.find_value(Enum.sort(object), fn
        {k, [_ | _] = list} when k not in ["markDefs", "children"] -> "#{k}: #{length(list)}"
        _ -> nil
      end)
  end

  defp truncate(text) do
    text = String.trim(text)
    if String.length(text) > 120, do: String.slice(text, 0, 117) <> "...", else: text
  end

  defp spans_html(%{"children" => children} = b) when is_list(children) do
    defs = Map.new(b["markDefs"] || [], &{&1["_key"], &1})

    Enum.map_join(children, fn
      %{"_type" => type} = object when is_binary(type) and type != "span" ->
        ~s(<span data-pt-object="#{attr_escape(Jason.encode!(object))}" contenteditable="false">) <>
          escape(object_label(object)) <> "</span>"

      %{"text" => text} = span when is_binary(text) ->
        inner = text |> escape() |> String.replace("\n", "<br>")

        (span["marks"] || [])
        |> Enum.reverse()
        |> Enum.reduce(inner, fn mark, acc -> wrap(mark, acc, defs) end)

      _ ->
        ""
    end)
  end

  defp spans_html(_), do: ""

  # The label an inline object shows: the readers' rule (inline.ex
  # inline_object_text/1), else its type.
  defp object_label(object) do
    Enum.find_value(~w(text title label name value), "[#{object["_type"]}]", fn key ->
      case object[key] do
        v when is_binary(v) and v != "" -> v
        _ -> nil
      end
    end)
  end

  defp wrap("strong", acc, _), do: "<strong>#{acc}</strong>"
  defp wrap("em", acc, _), do: "<em>#{acc}</em>"
  defp wrap("underline", acc, _), do: "<u>#{acc}</u>"
  defp wrap("strike-through", acc, _), do: "<s>#{acc}</s>"
  defp wrap("code", acc, _), do: "<code>#{acc}</code>"

  defp wrap(key, acc, defs) when is_binary(key) do
    case defs[key] do
      # A link whose address is refused (`LinkHref`: a `javascript:`, `data:`
      # or `vbscript:` address the API, an import or another client wrote) is
      # drawn as its words, as TanStack's field draws it, and its stored def
      # rides back by key (`{:def, k}`) unchanged (task-e1584dc1f1516991).
      %{"_type" => "link", "href" => href} when is_binary(href) ->
        if drawable_href?(href),
          do: ~s(<a href="#{escape(href)}" data-pt-def="#{escape(key)}">#{acc}</a>),
          else: ~s(<span data-pt-def="#{escape(key)}">#{acc}</span>)

      %{"_type" => "linkAnnotation"} = def ->
        case link_def_href(def) do
          href when is_binary(href) ->
            if drawable_href?(href),
              do:
                ~s(<a href="#{escape(href)}" data-pt-def="#{escape(key)}"#{link_extra_attrs(def)}>#{acc}</a>),
              else: ~s(<span data-pt-def="#{escape(key)}">#{acc}</span>)

          nil ->
            ~s(<span data-pt-def="#{escape(key)}">#{acc}</span>)
        end

      %{} ->
        ~s(<span data-pt-def="#{escape(key)}">#{acc}</span>)

      nil ->
        ~s(<span data-pt-mark="#{escape(key)}">#{acc}</span>)
    end
  end

  defp wrap(_mark, acc, _defs), do: acc

  # The link row's fields beside the target, as the attributes `link_extra/1`
  # reads back (task-025d7af119d6f0b8). A field the def lacks adds nothing, so
  # a link without them renders as before.
  defp link_extra_attrs(def) do
    [
      def["linkType"] == "dam" && ~s( data-link-kind="dam"),
      (def["linkType"] == "dam" and is_binary(def["damFileName"])) &&
        ~s( data-file-name="#{escape(def["damFileName"])}"),
      (link_kind(def) == "internal" and is_binary(def["linkParams"]) and def["linkParams"] != "") &&
        ~s( data-link-params="#{escape(def["linkParams"])}"),
      is_boolean(def["openInNewTab"]) && ~s( data-new-tab="#{def["openInNewTab"]}")
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.join()
  end

  defp link_kind(def) do
    case link_def_href(def) do
      "#internal:" <> _ -> "internal"
      _ -> def["linkType"]
    end
  end

  # An attribute value (the object's JSON) through Phoenix.HTML's escaper, which
  # also escapes `'`; `decode/1` reads every entity it emits back.
  defp attr_escape(text), do: text |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

  # Text with none of the four characters is as it is: a 50k-object block
  # drew 200k replaces of nothing (task-6a5c3e075299d4bc).
  defp escape(text) do
    if :binary.match(text, ["&", "<", ">", "\""]) == :nomatch, do: text, else: escaped(text)
  end

  defp escaped(text) do
    text
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
  end
end
