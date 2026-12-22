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
  box removes the block. A Sanity `linkAnnotation` shows as a link to its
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

  # A tag ends at the first `>` outside a quoted attribute value. A browser
  # may post a `>` in a value as it is (its `innerHTML` escaped only `&`, `"`
  # and the no-break space there until 2025), so `[^>]*` cut such a tag short:
  # the object or link was lost and the rest of its attribute became text. A
  # quote that opens no whole value (`a="x>`) ends the tag as before.
  @token ~r/<(\/?)([a-zA-Z][a-zA-Z0-9]*)((?:[^>"'=]++|=\s*+(?:"[^"]*+"|'[^']*+')(?=[\s\/>])|["'=])*+)>|([^<]+)|(<)/

  # One attribute of a tag: its name, then a value in double quotes, in single
  # quotes or in none. Read in order, so a name inside a value is not one.
  @attribute ~r/([^\s"'=<>\/]++)(?:\s*+=\s*+(?:"([^"]*+)"|'([^']*+)'|([^\s>]++)))?+/

  # A value with a `<` as it is, which `normalize/1` spells as `to_html/1` does.
  @raw_lt ~r/="[^"<]*+</

  # A link with none of the link row's fields (`link_extra/1`).
  @no_extra %{kind: nil, file_name: nil, params: nil, new_tab: nil}

  # How many stored definitions with one key and one address are read for the
  # words they mark, at most.
  @max_same 100

  @doc """
  Convert the editor's HTML to Portable Text blocks. `stored` is the field's
  current value: its mark definitions are what a `data-pt-def` span names, and
  a rebuilt block that renders to the same HTML as a stored one is that stored
  block. `opts`: `:field` (the field map, whose declared annotations decide
  what a link is), `:defs` and `:objects` (new mark definitions and inline
  objects by `_key`).
  """
  @spec from_html(String.t(), [map()], keyword()) :: [map()]
  def from_html(html, stored \\ [], opts \\ []) when is_binary(html) do
    # The field counts only by its declared annotations, so the save's parse
    # (`field:`) and the desk's read of the same post with the same blocks
    # (none) are one parse (task-6a5c3e075299d4bc).
    annotations = declared_annotations(Keyword.get(opts, :field))
    made = {Map.new(Keyword.get(opts, :defs, %{})), Map.new(Keyword.get(opts, :objects, %{}))}

    ParseMemo.parsed({html, stored, annotations, made}, fn ->
      parse_html(html, stored, annotations, made)
    end)
  end

  defp parse_html(html, stored, annotations, {new_defs, new_objects}) do
    stored = if value?(stored), do: stored, else: []

    # The inline objects the stored blocks hold, by `_key`. The editor HTML only
    # NAMES an object (its `_key` in `data-pt-object`); the object itself is
    # always taken from here, never from the client's attribute, which anyone
    # editing the HTML could rewrite. One with no `_key` is named by all it
    # holds (`{:keyless, object}`). A key is one block's own: `by_key/1`.
    stored_objects =
      by_key(
        for(
          {%{"_type" => "block", "children" => children}, j} <- Enum.with_index(stored),
          is_list(children),
          %{"_type" => t} = o when is_binary(t) and t != "span" <- children,
          do: {object_name(o), {j, o}}
        ),
        & &1
      )

    # An inline object the Studio has just made (`:objects`, by `_key`): the
    # editor names it like a stored one.
    stored_objects = Map.merge(stored_objects, made(new_objects))

    stored_defs =
      by_key(
        for(
          {%{"markDefs" => defs}, j} <- Enum.with_index(stored),
          is_list(defs),
          %{"_key" => k} = d <- defs,
          do: {k, {j, d}}
        ),
        &address/1
      )

    # A mark definition the Studio has just made (`:defs`, by `_key`), from
    # the annotation dialog: the editor names it like a stored one.
    stored_defs = Map.merge(stored_defs, made(new_defs))

    # The custom blocks (a `mediaModule`, a `quote`) the stored value holds, by
    # `_key`. The editor shows each as an inert `<div data-pt-block="key">`;
    # like an inline object, the block itself is always the stored one. Two
    # blocks can hold one key: their boxes take them in stored order.
    stored_blocks =
      stored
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
      keep_empty: stored != [],
      objects: stored_objects,
      defs: stored_defs,
      stored_blocks: stored_blocks,
      link_type: link_type(annotations, stored, html)
    }

    # Each token's byte range rides along, so a block knows the HTML it was
    # read from (`:src`), which `keep_stored/3` compares with a stored block.
    final =
      @token
      |> Regex.scan(html, return: :index)
      |> Enum.reduce(state, fn [{at, len} | parts], st ->
        step([nil | Enum.map(parts, &part(html, &1))], %{st | at: at, till: at + len})
      end)
      |> Map.merge(%{at: byte_size(html), till: byte_size(html)})
      |> flush()

    read = %{
      defs: stored_defs,
      stored: List.to_tuple(stored),
      link_type: final.link_type,
      annotations: annotations
    }

    final.blocks
    |> Enum.reverse()
    |> Enum.with_index()
    |> Enum.map(fn {block, i} -> finalize(block, i, read, {:beside, []}) end)
    |> keep_stored(stored, read)
  end

  defp part(_html, {-1, _len}), do: ""
  defp part(html, {at, len}), do: binary_part(html, at, len)

  defp object_name(%{"_key" => k}) when is_binary(k), do: k
  defp object_name(object), do: {:keyless, object}

  # `%{name => {stored index, value}}`. A key is unique in its own block only.
  # A name that stands for different values in the stored blocks holds them
  # all, `{:many, …}`: in stored order, by stored block, and by how the editor
  # shows them (`shown`). `pick/4` says which one a posted block means.
  defp by_key(entries, shown) do
    {map, many} =
      Enum.reduce(entries, {%{}, []}, fn {name, {_j, value} = entry}, {acc, many} ->
        case acc do
          %{^name => {:many, all}} -> {%{acc | name => {:many, [entry | all]}}, many}
          %{^name => {_, ^value}} -> {acc, many}
          %{^name => first} -> {%{acc | name => {:many, [entry, first]}}, [name | many]}
          _ -> {Map.put(acc, name, entry), many}
        end
      end)

    Enum.reduce(many, map, fn name, acc ->
      Map.update!(acc, name, fn {:many, all} ->
        all = Enum.reverse(all)
        shown = Enum.group_by(all, fn {_j, value} -> shown.(value) end)
        {:many, %{all: all, block: Map.new(all, &{elem(&1, 0), &1}), shown: shown}}
      end)
    end)
  end

  defp made(new), do: Map.new(new, fn {k, value} -> {k, {nil, value}} end)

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
  defp keep_stored(blocks, [], _read),
    do: for({block, _src, _open} <- blocks, not empty?(block), do: block)

  defp keep_stored(blocks, stored, read) do
    # The blocks that name a mark or an object more than one stored block has
    # under that key, by the position key they were read with: read again when
    # it is known which stored block each replaces (`adopt_keys/3`).
    open = for {%{"_key" => k}, _src, {cur, i}} <- blocks, into: %{}, do: {k, {cur, i}}
    again = fn block, near -> read_again(block, open[block["_key"]], read, near) end

    ParseMemo.around(fn ->
      blocks |> Enum.map(fn {block, src, _open} -> {block, src} end) |> keep(stored, again)
    end)
  end

  defp read_again(block, nil, _read, _near), do: block
  defp read_again(_block, {cur, i}, read, near), do: cur |> finalize(i, read, near.()) |> elem(0)

  defp keep(blocks, stored, again) do
    seen =
      Enum.map(stored, fn b ->
        html = to_html([b])
        frag = if Map.has_key?(b, "listItem"), do: fragment_html(b), else: html
        {{normalize(frag), drawn_list(b)}, html}
      end)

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

    blocks
    |> Enum.zip(posted)
    |> Enum.with_index()
    |> Enum.map_reduce(start, fn {{{block, _src}, {src, html}}, p}, {used, index} ->
      case fixed[p] do
        nil ->
          case take(index, used, src, html) do
            {nil, index} -> {{:rebuilt, block}, {used, index}}
            {i, index} -> {{:moved, elem(stored_at, i), i}, {MapSet.put(used, i), index}}
          end

        i ->
          {{:kept, elem(stored_at, i), i}, {used, index}}
      end
    end)
    |> elem(0)
    |> Enum.reject(&match?({:rebuilt, %{"_type" => "block", "children" => []}}, &1))
    |> adopt_keys(stored, again)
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
  # `&nbsp;`; `escape/1` writes `&quot;` and the character itself. In an
  # attribute it writes a `'` as is, and a `<` and a `>` as is or escaped, by
  # its age. A `>` is the same character either way. A `<` as it is counts
  # only inside a value (`escape_raw_lt/1`): in text it would read as a tag.
  defp normalize(html) do
    html
    |> then(&if Regex.match?(@raw_lt, &1), do: escape_raw_lt(&1), else: &1)
    |> String.replace(["&quot;", "&nbsp;", "&gt;", "&#39;", "&#13;"], fn
      "&quot;" -> "\""
      "&nbsp;" -> "\u00A0"
      "&gt;" -> ">"
      "&#39;" -> "'"
      "&#13;" -> "\r"
    end)
    |> then(fn
      "<li>" <> _ = li -> String.replace_suffix(li, "</li>", "")
      other -> other
    end)
  end

  defp escape_raw_lt(html) do
    Regex.replace(@token, html, fn
      whole, close, tag, attrs when tag != "" and attrs != "" ->
        if :binary.match(attrs, "<") == :nomatch,
          do: whole,
          else: "<#{close}#{tag}#{String.replace(attrs, "<", "&lt;")}>"

      whole, _close, _tag, _attrs ->
        whole
    end)
  end

  # An edited block takes the `_key` of the stored text block it replaces
  # (`PortableTextPairing`: by its place between kept blocks, or by its words
  # beside an insert) when no kept block holds that key, so editing a word
  # does not rekey its paragraph. Anything else keeps the key `from_html/1`
  # gave it, unless another block of the save holds it.
  #
  # `again.(block, near)` reads a block whose marks or objects have a key that
  # more than one stored block has against the one it replaces, or, for a new
  # block (the other half of a split), against the ones it sits beside.
  defp adopt_keys(kept, stored, again) do
    taken =
      for {kind, %{"_key" => k}, _i} when kind in [:kept, :moved] <- kept,
          into: MapSet.new(),
          do: k

    pairs = PortableTextPairing.pairs(kept, stored)
    at = List.to_tuple(kept)

    {blocks, _taken} =
      kept
      |> Enum.with_index()
      |> Enum.map_reduce(taken, fn
        {{kind, block, _i}, _p}, taken when kind in [:kept, :moved] ->
          {{:fixed, block}, taken}

        {{:rebuilt, block}, p}, taken ->
          j = pairs[p]
          block = again.(block, fn -> if j, do: {:own, j}, else: beside(at, pairs, p) end)

          case j && Enum.at(stored, j) do
            nil ->
              {{:unpaired, block}, taken}

            %{"_key" => k} = old when is_binary(k) ->
              if MapSet.member?(taken, k),
                do: {{:unpaired, block}, taken},
                else: {{:fixed, adopt(block, old, k)}, MapSet.put(taken, k)}

            # A stored block with no key keeps its fields and takes the one
            # this save gave it.
            old ->
              {{:unpaired, adopt(block, old, block["_key"])}, taken}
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

  # The stored blocks of the blocks before and after position `p`.
  defp beside(kept, pairs, p) do
    find = fn range ->
      Enum.find_value(range, fn q ->
        case elem(kept, q) do
          {:rebuilt, _block} -> pairs[q]
          {_kind, _block, i} -> i
        end
      end)
    end

    near = [find.((p - 1)..0//-1), find.((p + 1)..(tuple_size(kept) - 1)//1)]
    {:beside, Enum.reject(near, &is_nil/1)}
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
  # same, and any field the stored span carries beside them. A stored span
  # with no `_key` is matched the same way and gets one.
  defp adopt(block, old, key) do
    old_children = old["children"] || []
    stored_spans = for %{"_type" => "span"} = s <- old_children, do: s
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
              case keep_span(span, Enum.at(stored_spans, si)) do
                %{"_key" => k} = span when is_binary(k) ->
                  {span, used}

                span ->
                  k = fresh_span_key(key, i, used)
                  {Map.put(span, "_key", k), MapSet.put(used, k)}
              end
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
    stored =
      if Enum.sort(span["marks"]) == Enum.sort(stored["marks"] || []),
        do: stored,
        else: Map.put(stored, "marks", span["marks"])

    Map.merge(stored, %{
      "_type" => "span",
      "text" => keep_whitespace(span["text"], stored["text"])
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
  # the two are the same character when a span is matched. A line break is
  # drawn as `<br>` whether it was stored as `\n`, `\r\n` or `\r`.
  defp fold_space(text) when is_binary(text) do
    String.replace(text, ["\u00A0", "\r\n", "\r"], &if(&1 == "\u00A0", do: " ", else: "\n"))
  end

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
      {"/", "div"} -> %{state | block_skip: n - 1}
      _ -> state
    end
  end

  defp step([_, close, tag | rest], state) when tag != "" do
    attrs = attributes(Enum.at(rest, 0, ""))
    tag = String.downcase(tag)

    case {close, tag} do
      {"", "div"} when attrs != [] ->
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

    {blocks, stored} =
      case state.stored_blocks do
        %{^key => [object, next | rest]} = stored ->
          {[{:block_object, object} | state.blocks], %{stored | key => [next | rest]}}

        %{^key => [object]} = stored ->
          {[{:block_object, object} | state.blocks], stored}

        stored ->
          {state.blocks, stored}
      end

    %{state | blocks: blocks, stored_blocks: stored, block_skip: 1}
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
    # `data-refused-href`, which `LegacyRichHtml` writes for an address the
    # allowlist refused, counts as the address and is refused again.
    href =
      Enum.find_value(attrs, "", fn {name, _quoted?, value} ->
        if String.ends_with?(name, "href") and value != nil, do: decode(value)
      end)

    extra = link_extra(attrs)

    # An address the allowlist refuses (`LinkHref`) is not linked: the words
    # stay, without the mark (task-e1584dc1f1516991).
    mark =
      if drawable_href?(href),
        do: link_mark(def_key(attrs, state), href, extra),
        else: {:link, :refused, nil}

    %{state | marks: state.marks ++ [mark]}
  end

  # An empty address is drawn and read as before.
  defp drawable_href?(href), do: href == "" or LinkHref.allowed?(href)

  defp link_mark(nil, href, extra), do: {:link, href, extra}
  defp link_mark(key, href, extra), do: {:link_def, key, href, extra}

  # An empty key counts only where a stored mark definition has it.
  defp def_key(attrs, state) do
    case attr_present(attrs, "data-pt-def") do
      "" -> if is_map_key(state.defs, ""), do: "", else: nil
      key -> key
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

  # Only the name is read from the client's attribute; the object is the stored
  # one with that `_key`, or the stored one with no key that is the same in all
  # it holds. An unknown or forged name is `:error`, so the span falls through
  # to a plain one and its label stays as text. Where the stored blocks hold
  # different objects under one key, the choice waits (`finalize/4`).
  defp stored_object(json, objects) do
    with {:ok, %{} = posted} <- Jason.decode(json),
         {from, object} <- Map.get(objects, object_name(posted)) do
      {:ok, if(from == :many, do: {{:many, object}, posted}, else: object)}
    else
      _ -> :error
    end
  end

  defp open_mark_span(state, attrs) do
    mark =
      cond do
        name = attr(attrs, "data-pt-mark") -> name
        key = def_key(attrs, state) -> {:def, key}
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

  # A tag's attributes in order, `{name, quoted?, value as written}`. Read once
  # per tag, so a value that looks like an attribute (`?q=data-pt-def='x'`) is
  # never read as one.
  @names ~w(contenteditable data-file-name data-link-kind data-link-params data-new-tab
            data-pt-block data-pt-def data-pt-mark data-pt-object href)

  defp attributes(""), do: []

  defp attributes(attrs) do
    for [_ | parts] <- Regex.scan(@attribute, attrs) do
      case parts do
        [name] -> {attr_name(name), false, nil}
        [name, dq] -> {attr_name(name), true, dq}
        [name, "", sq] -> {attr_name(name), true, sq}
        [name, "", "", bare] -> {attr_name(name), false, bare}
      end
    end
  end

  defp attr_name(name) when name in @names, do: name
  defp attr_name(name), do: String.downcase(name)

  defp attr(attrs, name) do
    case attr_present(attrs, name) do
      "" -> nil
      value -> value
    end
  end

  # Like `attr/2`, but an attribute set to "" reads as "" and only a missing
  # one as nil: an empty `data-link-params` clears the stored parameters.
  defp attr_present(attrs, name) do
    case List.keyfind(attrs, name, 0) do
      {_name, true, value} -> decode(value)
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

    cond do
      text != "" or has_object -> %{state | cur: nil, blocks: [cur | state.blocks]}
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

  # The block, the HTML it was read from, and `{cur, i}` when it is to be read
  # again once it is known which stored block it replaces: it names a mark or an
  # object by a key more than one stored block has, or shows one key with two
  # addresses. `near` is that stored block (`{:own, j}`), or for a new block the
  # ones beside it (`{:beside, [j]}`).
  defp finalize({:block_object, object}, _i, _read, _near), do: {object, nil, nil}

  defp finalize(cur, i, read, near) do
    key = "b#{i}"
    spans = cur.spans |> Enum.reverse() |> trim_edges()

    # The keys of the stored definitions this block names: a new link takes
    # none of them (it took `b0m0` from the link after it, which then got the
    # new link's address).
    held =
      if read.defs == %{},
        do: %{},
        else:
          for(%{marks: marks} <- spans, use <- marks, k = def_name(use), into: %{}, do: {k, use})

    ctx = Map.merge(read, %{key: key, near: near, spans: spans, held: held})

    # `defs`: the block's mark definitions. `named`: the `_key` here of each
    # posted definition, by its posted key and by that key and its address.
    {children, acc} =
      spans
      |> Enum.with_index()
      |> Enum.map_reduce(%{defs: [], named: %{}, open: false}, fn
        {%{object: {{:many, many}, posted}}, _j}, acc ->
          {pick_object(many, posted, near), %{acc | open: true}}

        {%{object: object}, _j}, acc ->
          {object, acc}

        {span, j}, acc ->
          {marks, acc} = Enum.map_reduce(span.marks, acc, &read_mark(&1, &2, span.text, ctx))
          marks = Enum.reject(marks, &is_nil/1)

          {%{"_type" => "span", "_key" => "#{key}s#{j}", "text" => span.text, "marks" => marks},
           acc}
      end)

    defs = acc.defs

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

    {block, cur[:src], if(acc.open, do: {cur, i})}
  end

  defp def_name({:link_def, k, _href, _extra}), do: k
  defp def_name({:def, k}), do: k
  defp def_name(_mark), do: nil

  # One posted mark as the span's mark: `{name or nil, acc}`.
  defp read_mark({:link, :refused, _extra}, acc, _text, _ctx), do: {nil, acc}
  defp read_mark({:link, href, extra}, acc, _text, ctx), do: add_link(href, extra, acc, ctx)

  defp read_mark({:link_def, k, href, extra} = use, acc, text, ctx) do
    cond do
      is_map_key(ctx.defs, k) -> stored_mark(use, k, acc, text, ctx)
      is_map(ctx.annotations) -> {nil, acc}
      true -> add_link(href, extra, acc, ctx)
    end
  end

  defp read_mark({:def, k} = use, acc, text, ctx),
    do: if(is_map_key(ctx.defs, k), do: stored_mark(use, k, acc, text, ctx), else: {nil, acc})

  defp read_mark(mark, acc, _text, _ctx), do: {mark, acc}

  defp add_link(href, extra, acc, ctx) do
    {k, defs} = new_link(ctx, href, extra, acc.defs)
    {k, %{acc | defs: defs}}
  end

  # A posted name of a stored mark definition. One key shown with two addresses
  # is two links (one of them moved here from another block): the second is the
  # stored one with that address, under a key of its own.
  defp stored_mark(use, k, %{named: named} = acc, text, ctx) do
    address = address(use)

    case named do
      %{{^k, ^address} => here} ->
        {here, acc}

      %{^k => first} ->
        case moved_def(ctx.defs[k], address, ctx) do
          nil -> {first, %{acc | open: true}}
          def -> use |> name_def(k, address, def, acc, ctx) |> opened()
        end

      _ ->
        case ctx.defs[k] do
          {:many, many} ->
            def = pick_def(many, use, address, text, ctx)
            use |> name_def(k, address, def, acc, ctx) |> opened()

          {_j, def} ->
            name_def(use, k, address, def, acc, ctx)
        end
    end
  end

  defp opened({mark, acc}), do: {mark, %{acc | open: true}}

  defp name_def(use, k, address, def, acc, ctx) do
    taken? = fn key -> Enum.any?(acc.defs, &(&1["_key"] == key)) end
    def = edited_def(use, def, ctx.annotations)

    # Under the key it has in the stored block, unless another definition of
    # this block holds that.
    here = if taken?.(def["_key"]), do: free_key(ctx.key, acc.defs, ctx.held), else: def["_key"]
    named = acc.named |> Map.put_new(k, here) |> Map.put({k, address}, here)
    {here, %{acc | defs: acc.defs ++ [Map.put(def, "_key", here)], named: named}}
  end

  # In a field that declares its annotations, the annotation dialog edits a
  # mark definition, never the link's HTML: the stored def is kept as it is.
  defp edited_def({:link_def, _k, href, extra}, def, :open) do
    extra = carried_params(extra, def, href)
    def |> edited_link_def(href, extra) |> with_link_extra(extra)
  end

  defp edited_def(_use, def, _annotations), do: def

  # Which of the stored definitions with this key the block means: the one in
  # the stored block it replaces, whatever address the editor gave it. But when
  # that one is also in the block with its own address, this one was moved here.
  # A new block means one with the address shown, first the one whose marked
  # words these are, then one beside it.
  defp pick_def(many, use, address, _text, %{near: {:own, j}} = ctx)
       when is_map_key(many.block, j) do
    {_j, own} = many.block[j]
    shown = address(own)

    if address == shown or not shown_too?(ctx.spans, def_name(use), shown),
      do: own,
      else: elem(hd(many.shown[address] || [{j, own}]), 1)
  end

  defp pick_def(many, use, address, text, ctx) do
    same = Map.get(many.shown, address, [])
    near = near(many, ctx.near)
    near_same = Enum.filter(near, fn {_j, def} -> address(def) == address end)
    k = def_name(use)
    words = fn {j, _def} -> String.contains?(marked_text(elem(ctx.stored, j), k), text) end

    {_j, def} =
      Enum.find(near_same, words) || same |> Enum.take(@max_same) |> Enum.find(words) ||
        List.first(near_same ++ Enum.take(same, 1) ++ near ++ Enum.take(many.all, 1))

    def
  end

  # An inline object's attribute holds all of the object as it was drawn, so
  # the one that is the same is meant; else (it was edited since) the one of
  # the stored block this one replaces, or beside it.
  defp pick_object(many, posted, near) do
    [{_j, object} | _] = Map.get(many.shown, posted, []) ++ near(many, near) ++ many.all
    object
  end

  defp near(many, {:own, j}), do: near(many, {:beside, [j]})
  defp near(many, {:beside, js}), do: for(j <- js, entry = many.block[j], do: entry)

  # The stored definition behind a key's second address: one with that key, or,
  # after a save that gave it a key of its own, one of the block's own.
  defp moved_def({:many, %{shown: %{} = shown}}, address, _ctx) when is_map_key(shown, address),
    do: shown[address] |> hd() |> elem(1)

  defp moved_def(_entry, address, %{near: {:own, j}} = ctx) do
    case elem(ctx.stored, j) do
      %{"markDefs" => defs} when is_list(defs) -> Enum.find(defs, &(address(&1) == address))
      _ -> nil
    end
  end

  defp moved_def(_entry, _address, _ctx), do: nil

  defp shown_too?(spans, k, address) do
    Enum.any?(spans, fn span ->
      Enum.any?(Map.get(span, :marks, []), &(def_name(&1) == k and address(&1) == address))
    end)
  end

  defp marked_text(%{"children" => children}, k) when is_list(children) do
    Enum.map_join(children, fn
      %{"text" => text, "marks" => marks} when is_binary(text) and is_list(marks) ->
        if k in marks, do: text, else: ""

      _child ->
        ""
    end)
  end

  defp marked_text(_block, _k), do: ""

  # The address and the link fields a mark is shown with in the editor, posted
  # or stored; nil for one that is not shown as a link (`wrap/3`).
  defp address({:link_def, _k, href, extra}), do: {href, extra}
  defp address({:def, _k}), do: nil

  defp address(%{} = def) do
    href = link_def_href(def)

    if is_binary(href) and drawable_href?(href),
      do: {href, Map.merge(@no_extra, shown_extra(def))},
      else: nil
  end

  defp shown_extra(%{"_type" => "linkAnnotation"} = def) do
    dam? = def["linkType"] == "dam"
    params = def["linkParams"]

    %{
      kind: if(dam?, do: "dam"),
      file_name: if(dam? and is_binary(def["damFileName"]), do: def["damFileName"]),
      params: if(link_kind(def) == "internal" and is_binary(params) and params != "", do: params),
      new_tab: if(is_boolean(def["openInNewTab"]), do: def["openInNewTab"])
    }
  end

  defp shown_extra(_def), do: %{}

  # A field that declares its annotations and none can hold an address: the
  # link's text is kept without a mark.
  defp new_link(%{link_type: nil, annotations: %{}}, _href, _extra, defs), do: {nil, defs}

  defp new_link(%{link_type: link_type, annotations: annotations} = ctx, href, extra, defs) do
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
        k = free_key(ctx.key, defs, ctx.held)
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

  defp free_key(key, defs, held, n \\ 0) do
    k = "#{key}m#{n}"

    if is_map_key(held, k) or Enum.any?(defs, &(&1["_key"] == k)),
      do: free_key(key, defs, held, n + 1),
      else: k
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
        {"#13;", "\r"},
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
    do: ParseMemo.parsed({:html, b}, fn -> block_html(b) end)

  defp drawn_block(b), do: block_html(b)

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
    ~s(<div data-pt-block="#{value(key)}" data-pt-type="#{value(type)}" ) <>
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
        inner = text |> escape() |> String.replace(["\r\n", "\n", "\r"], "<br>")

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
          do: ~s(<a href="#{value(href)}" data-pt-def="#{value(key)}">#{acc}</a>),
          else: ~s(<span data-pt-def="#{value(key)}">#{acc}</span>)

      %{"_type" => "linkAnnotation"} = def ->
        case link_def_href(def) do
          href when is_binary(href) ->
            if drawable_href?(href),
              do:
                ~s(<a href="#{value(href)}" data-pt-def="#{value(key)}"#{link_extra_attrs(def)}>#{acc}</a>),
              else: ~s(<span data-pt-def="#{value(key)}">#{acc}</span>)

          nil ->
            ~s(<span data-pt-def="#{value(key)}">#{acc}</span>)
        end

      %{} ->
        ~s(<span data-pt-def="#{value(key)}">#{acc}</span>)

      nil ->
        ~s(<span data-pt-mark="#{value(key)}">#{acc}</span>)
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
        ~s( data-file-name="#{value(def["damFileName"])}"),
      (link_kind(def) == "internal" and is_binary(def["linkParams"]) and def["linkParams"] != "") &&
        ~s( data-link-params="#{value(def["linkParams"])}"),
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

  # A value in a double-quoted attribute. A browser reads a carriage return in
  # the HTML as a line feed, so it is written as a reference.
  defp value(text), do: text |> escape() |> String.replace("\r", "&#13;")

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
