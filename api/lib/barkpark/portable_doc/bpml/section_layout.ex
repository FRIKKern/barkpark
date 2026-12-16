defmodule Barkpark.PortableDoc.Bpml.SectionLayout do
  @moduledoc """
  A section's `layout` in BPML: the `<layout>` element, the first child of its
  `<section>`.

  The layout is JSON; BPML spells it the way it spells every other record
  (`<stats>`/`<stat>`, `<meta>`/`<tag>`): an object is an element, a scalar is
  an attribute, a short list of scalars is a comma list (`xlabels`), and a
  keyed object (`frames`, `places`) is one child element per key, the key in
  its `name`/`id` attribute.

      <section id="pinned">
        <layout mode="place">
          <grid row="md" gap="sm"/>
          <frame name="wide" cols="12" ref="true">
            <places>
              <place id="reed-copy" area="1,1,3,7" z="0"/>
            </places>
          </frame>
          <frame name="compact" cols="4">
            <pin by="editor" reason="Keep the pool above the bank note."/>
            <places>
              <place id="reed-copy" area="1,1,2,5" z="0" focal="0.75,0.5"/>
            </places>
          </frame>
          <relations>
            <relation rel="lead" block="reed-copy"/>
          </relations>
        </layout>
        <p id="reed-copy">Reeds bend over the pool.</p>
      </section>

  `<places>` and `<relations>` are wrappers because an empty one is data: a
  frame with `places: {}` is pinned with nothing placed, one without is
  derived; `relations: []` is a list `relate` can add to. A grid-mode layout
  (`mode gap tracks`) is the bare `<layout …/>`.

  ## What prints

  `tree/1` prints a layout only when the element reads back to the very same
  value (`decode(tree(layout)) === layout`). A key this vocabulary lacks, a
  number stored as a string, an id holding a comma: the layout is not printed
  at all, as before this element existed, and `Bpml.WriteWall` keeps refusing
  an edit of the section, naming the path.

  `check/2` is the push's gate for an edited place layout: the seam 1 check
  the arrangement verbs use (`Patch.Seam1.new_findings/2`).
  """

  alias Barkpark.PortableDoc.Bpml.Parser
  alias Barkpark.PortableDoc.Patch.Seam1

  @typedoc "An element: tag, attributes in order, children, and the line it opened on (nil when printed)."
  @type tree :: {String.t(), [{String.t(), String.t()}], [tree], pos_integer() | nil}

  # Each element's attributes, in print order, with how the text reads back.
  @attrs %{
    "layout" => [{"mode", :str}, {"gap", :str}, {"tracks", :num}],
    "grid" => [{"row", :str}, {"gap", :str}],
    "frame" => [{"name", :str}, {"cols", :num}, {"ref", :bool}],
    "pin" => [{"by", :str}, {"reason", :str}],
    "places" => [],
    "place" => [{"id", :str}, {"area", :nums}, {"z", :num}, {"focal", :nums}],
    "relations" => [],
    "relation" => [{"rel", :str}, {"block", :str}, {"blocks", :strs}, {"edge", :str}]
  }

  @children %{
    "layout" => ~w(grid frame relations),
    "frame" => ~w(pin places),
    "places" => ~w(place),
    "relations" => ~w(relation)
  }

  @doc "Each element's attribute row, for the grammar's contract (`Parser.block_attrs/0`)."
  @spec attr_rows() :: %{String.t() => [String.t()]}
  def attr_rows, do: Map.new(@attrs, fn {tag, row} -> {tag, Enum.map(row, &elem(&1, 0))} end)

  # ── print ───────────────────────────────────────────────────────────────────

  @doc "The `<layout>` element for `layout`, or nil when it would not read back the same."
  @spec tree(term()) :: tree | nil
  def tree(layout) when is_map(layout) do
    tree = encode(layout)
    if decode(tree) === {:ok, layout}, do: tree
  catch
    :unspellable -> nil
  end

  def tree(_layout), do: nil

  defp encode(layout) do
    known!(layout, ~w(mode gap tracks grid frames relations))

    grid =
      case Map.fetch(layout, "grid") do
        {:ok, grid} when is_map(grid) ->
          known!(grid, ~w(row gap))
          [element("grid", grid, [])]

        {:ok, _other} ->
          throw(:unspellable)

        :error ->
          []
      end

    frames =
      case Map.get(layout, "frames") do
        nil -> []
        frames when is_map(frames) -> frames |> Enum.sort_by(&frame_order/1) |> Enum.map(&frame/1)
        _other -> throw(:unspellable)
      end

    relations =
      case Map.fetch(layout, "relations") do
        {:ok, list} when is_list(list) -> [{"relations", [], Enum.map(list, &relation/1), nil}]
        {:ok, _other} -> throw(:unspellable)
        :error -> []
      end

    element("layout", layout, grid ++ frames ++ relations)
  end

  # The wide frame first, as the editor lists it; the rest by name.
  defp frame_order({name, _frame}), do: {name != "wide", name}

  defp frame({name, frame}) when is_map(frame) do
    known!(frame, ~w(cols ref pin places))

    pin =
      case Map.fetch(frame, "pin") do
        {:ok, pin} when is_map(pin) ->
          known!(pin, ~w(by reason))
          [element("pin", pin, [])]

        {:ok, _other} ->
          throw(:unspellable)

        :error ->
          []
      end

    places =
      case Map.fetch(frame, "places") do
        {:ok, places} when is_map(places) ->
          [{"places", [], places |> Enum.sort() |> Enum.map(&place/1), nil}]

        {:ok, _other} ->
          throw(:unspellable)

        :error ->
          []
      end

    element("frame", Map.put(frame, "name", name), pin ++ places)
  end

  defp frame(_other), do: throw(:unspellable)

  defp place({id, place}) when is_map(place) do
    known!(place, ~w(area z focal))
    element("place", Map.put(place, "id", id), [])
  end

  defp place(_other), do: throw(:unspellable)

  defp relation(relation) when is_map(relation) do
    known!(relation, ~w(rel block blocks edge))
    element("relation", relation, [])
  end

  defp relation(_other), do: throw(:unspellable)

  defp known!(map, keys) do
    if Enum.all?(Map.keys(map), &(&1 in keys)), do: :ok, else: throw(:unspellable)
  end

  defp element(tag, map, children) do
    attrs =
      for {key, kind} <- @attrs[tag],
          Map.has_key?(map, key),
          do: {key, text(Map.fetch!(map, key), kind)}

    {tag, attrs, children, nil}
  end

  defp text(list, kind) when kind in [:nums, :strs] and is_list(list),
    do: Enum.map_join(list, ",", &scalar/1)

  defp text(value, _kind), do: scalar(value)

  defp scalar(value) when is_binary(value) or is_number(value) or is_boolean(value),
    do: to_string(value)

  defp scalar(_other), do: throw(:unspellable)

  # ── read ────────────────────────────────────────────────────────────────────

  @doc """
  The layout a `<layout>` element reads as, or the errors that teach its
  shape: `{message, hint, line}` each. `read/1` has checked each element's
  attributes and children's tags already.
  """
  @spec decode(tree) :: {:ok, map()} | {:error, [{String.t(), String.t(), pos_integer() | nil}]}
  def decode({"layout", attrs, children, _line}) do
    {layout, errors} =
      Enum.reduce(children, {typed("layout", attrs), []}, fn child, {layout, errors} ->
        layout_child(child, layout, errors)
      end)

    if errors == [], do: {:ok, layout}, else: {:error, Enum.reverse(errors)}
  end

  defp layout_child({"grid", attrs, _children, line}, layout, errors),
    do: once(layout, "grid", typed("grid", attrs), errors, line, "<grid>")

  defp layout_child({"relations", _attrs, children, line}, layout, errors) do
    list = for {"relation", attrs, _, _} <- children, do: typed("relation", attrs)
    once(layout, "relations", list, errors, line, "<relations>")
  end

  defp layout_child({"frame", attrs, children, line}, layout, errors) do
    case typed("frame", attrs) do
      %{"name" => name} = frame when is_binary(name) and name != "" ->
        {frame, errors} =
          Enum.reduce(children, {Map.delete(frame, "name"), errors}, &frame_child/2)

        frames = Map.get(layout, "frames", %{})

        if Map.has_key?(frames, name),
          do: {layout, [twice(~s(<frame name="#{name}">), line) | errors]},
          else: {Map.put(layout, "frames", Map.put(frames, name, frame)), errors}

      _no_name ->
        {layout,
         [
           {"a <frame> has no name", ~s(name the frame it lays out: <frame name="wide" …>), line}
           | errors
         ]}
    end
  end

  defp frame_child({"pin", attrs, _children, line}, {frame, errors}),
    do: once(frame, "pin", typed("pin", attrs), errors, line, "<pin>")

  defp frame_child({"places", _attrs, children, line}, {frame, errors}) do
    {places, errors} = Enum.reduce(children, {%{}, errors}, &place_child/2)
    once(frame, "places", places, errors, line, "<places>")
  end

  defp place_child({"place", attrs, _children, line}, {places, errors}) do
    case typed("place", attrs) do
      %{"id" => id} = place when is_binary(id) and id != "" ->
        if Map.has_key?(places, id),
          do: {places, [twice(~s(<place id="#{id}">), line) | errors]},
          else: {Map.put(places, id, Map.delete(place, "id")), errors}

      _no_id ->
        {places,
         [
           {"a <place> has no id", ~s(name the block it places: <place id="…" area="…"/>), line}
           | errors
         ]}
    end
  end

  defp once(map, key, value, errors, line, what) do
    if Map.has_key?(map, key),
      do: {map, [twice(what, line) | errors]},
      else: {Map.put(map, key, value), errors}
  end

  defp twice(what, line),
    do: {"#{what} appears twice in one layout", "keep one #{what}; merge what the two hold", line}

  defp typed(tag, attrs) do
    for {key, kind} <- @attrs[tag], {^key, text} <- [List.keyfind(attrs, key, 0)], into: %{} do
      {key, read(text, kind)}
    end
  end

  defp read(text, :str), do: text
  defp read(text, :num), do: num(text)
  defp read("true", :bool), do: true
  defp read("false", :bool), do: false
  defp read(text, :bool), do: text
  defp read("", kind) when kind in [:nums, :strs], do: []
  defp read(text, :nums), do: text |> String.split(",") |> Enum.map(&num/1)
  defp read(text, :strs), do: String.split(text, ",")

  defp num(text) do
    case Integer.parse(text) do
      {i, ""} ->
        i

      _ ->
        case Float.parse(text) do
          {f, ""} -> f
          _ -> text
        end
    end
  end

  # ── the parser's reader ─────────────────────────────────────────────────────

  @doc """
  Read a section's `<layout>` at `cur`, the parser's cursor just inside
  `<section>`, with the parser's own lexer: `{layout | nil, errors, cur}`,
  errors newest first as the parser collects them. Anything but a `<layout>`
  there reads as no layout and moves nothing. Each element is checked against
  its attribute row and may hold only the elements its row in `@children`
  names; `decode/1` then reads the elements as the layout.
  """
  @spec read({String.t(), pos_integer()}) :: {map() | nil, [map()], {String.t(), pos_integer()}}
  def read(cur) do
    cur = Parser.skip_ws(cur)

    with {<<"<layout", c, _::binary>>, _} when c in [?\s, ?\t, ?\n, ?\r, ?>, ?/] <- cur,
         {:ok, "layout", attrs, sc, cur2} <- Parser.open_tag(cur) do
      case element("layout", attrs, sc, Parser.line(cur), cur2) do
        {:ok, tree, cur} ->
          case decode(tree) do
            {:ok, layout} ->
              {layout, [], cur}

            {:error, faults} ->
              {nil, Enum.reverse(for {m, h, ln} <- faults, do: Parser.err("layout", m, ln, h)),
               cur}
          end

        {:skip, errors, cur} ->
          {nil, errors, cur}
      end
    else
      {:error, e} -> {nil, [e], Parser.skip_to_next_tag(cur)}
      _not_layout -> {nil, [], cur}
    end
  end

  defp element(tag, attrs, sc, ln, cur) do
    attr_errors = Parser.check_attrs(tag, attrs, ln) ++ repeated_attrs(tag, attrs, ln)
    {children, errors, cur} = if sc, do: {[], [], cur}, else: children(tag, cur, [], [])

    case errors ++ Enum.reverse(attr_errors) do
      [] -> {:ok, {tag, attrs, children, ln}, cur}
      errors -> {:skip, errors, cur}
    end
  end

  # typed/2 reads one value per key. Reject a second one before it can be
  # discarded and the push can save only part of the author's edit.
  defp repeated_attrs(tag, attrs, ln) do
    counts = Enum.frequencies_by(attrs, &elem(&1, 0))

    for {key, _kind} <- @attrs[tag], Map.get(counts, key, 0) > 1 do
      Parser.err(
        "layout",
        "<#{tag}> has more than one #{key} attribute",
        ln,
        "keep only the #{key} value you want on this <#{tag}>"
      )
    end
  end

  defp children(parent, cur, children, errors) do
    cur = Parser.skip_ws(cur)
    ln = Parser.line(cur)

    case Parser.peek(cur) do
      :close ->
        {errors, cur} = Parser.expect_close(parent, cur, errors)
        {Enum.reverse(children), errors, cur}

      :eof ->
        e = Parser.err("unclosed-tag", "<#{parent}> is never closed", ln, "add </#{parent}>")
        {Enum.reverse(children), [e | errors], cur}

      :text ->
        {_text, cur2} = Parser.raw_text(cur)
        hint = "a layout holds elements only; each value is an attribute"
        e = Parser.err("stray-text", "text inside <#{parent}>", ln, hint)
        children(parent, cur2, children, [e | errors])

      :tag ->
        case Parser.open_tag(cur) do
          {:error, e} ->
            children(parent, Parser.skip_to_next_tag(cur), children, [e | errors])

          {:ok, tag, attrs, sc, cur2} ->
            allowed = Map.get(@children, parent, [])

            if tag in allowed do
              case element(tag, attrs, sc, ln, cur2) do
                {:ok, child, cur3} -> children(parent, cur3, [child | children], errors)
                {:skip, es, cur3} -> children(parent, cur3, children, es ++ errors)
              end
            else
              e = wrong_child(parent, tag, allowed, ln)
              children(parent, Parser.consume_element(tag, sc, cur2), children, [e | errors])
            end
        end
    end
  end

  defp wrong_child(parent, tag, [], ln),
    do:
      Parser.err(
        "wrong-child",
        "<#{parent}> holds nothing, found <#{tag}>",
        ln,
        "close it: <#{parent} …/>"
      )

  defp wrong_child(parent, tag, allowed, ln),
    do:
      Parser.err(
        "wrong-child",
        "<#{parent}> holds only " <>
          Enum.map_join(allowed, ", ", &"<#{&1}>") <> ", found <#{tag}>",
        ln,
        "move <#{tag}> to where it belongs, or take it out"
      )

  # ── the push's gate ─────────────────────────────────────────────────────────

  @doc """
  `:ok`, or the refusal for a push whose `target` blocks hold a place-layout
  section, at any depth, that breaks seam 1 in a way the stored section with
  its id did not: the gate the arrangement verbs use
  (`Patch.Seam1.new_findings/2`). A section the push leaves as stored is not
  read; a new one is read against nothing.
  """
  @spec check([map()], [map()]) :: :ok | {:refused, map()}
  def check(stored, target) when is_list(stored) and is_list(target) do
    before = sections(stored, %{})

    target
    |> sections(%{})
    |> Enum.sort()
    |> Enum.find_value(:ok, fn {id, section} ->
      old = Map.get(before, id)

      with true <- placed?(section) and section != old,
           [fault | _] <- Seam1.new_findings(old, section) do
        refuse(id, fault)
      else
        _ -> nil
      end
    end)
  end

  defp placed?(%{"layout" => %{"mode" => "place"}}), do: true
  defp placed?(_section), do: false

  # Every section with an id, at any depth, by id.
  defp sections(%{"type" => "section", "id" => id} = block, acc) when is_binary(id),
    do: block |> Map.values() |> sections(Map.put_new(acc, id, block))

  defp sections(%{} = map, acc), do: map |> Map.values() |> sections(acc)
  defp sections(list, acc) when is_list(list), do: Enum.reduce(list, acc, &sections/2)
  defp sections(_leaf, acc), do: acc

  defp refuse(id, fault) do
    {:refused,
     %{
       code: "bpml",
       message:
         ~s(section "#{id}": its layout would break seam 1 at #{fault.path}: #{fault.message}),
       hint:
         "fix that section's <layout>: when you take a block out, take out its <place> lines too; or pull again",
       paths: [~s(section "#{id}".#{fault.path})]
     }}
  end
end
