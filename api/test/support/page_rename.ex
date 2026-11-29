defmodule BarkparkWeb.PageRename do
  @moduledoc """
  What a page posts from its row rich text editors once LiveView has moved
  them (task-3b4ece996f6d66fe): `bp-rt-rename.js` (#29366) gives each
  moved editor's inputs the name of its wrapper's patched
  `data-pt-subfield`. LiveViewTest keeps an ignored wrapper's children as
  drawn and runs no JS, so a test that reads the inputs inside a moved
  wrapper reads the names of the index the row had.
  """

  import Phoenix.LiveViewTest, only: [render: 1]

  @doc "The page's `doc[...]` inputs by name, each rich text input under its wrapper's place."
  def inputs(view) do
    doc = parse(view)
    names = hidden_names(doc)

    doc
    |> LazyHTML.query(~s(#editor-form input[name^="doc["], #editor-form textarea[name^="doc["]))
    |> Enum.map(fn node ->
      [name] = LazyHTML.attribute(node, "name")

      value =
        case LazyHTML.tag(node) do
          ["textarea"] -> LazyHTML.text(node)
          _ -> List.first(LazyHTML.attribute(node, "value")) || ""
        end

      {Map.get(names, one(node, "id"), name), value}
    end)
    |> Map.new()
  end

  @doc "The page's `_bp_rt_owner[]` values, each moved editor's entry named by its wrapper's place."
  def owners(view) do
    doc = parse(view)

    renamed =
      for w <- LazyHTML.query(doc, "#editor-form [data-pt-subfield]"),
          [hidden] <- [Enum.to_list(LazyHTML.query(w, ~s(input[id^="bp-rt-hidden-"])))],
          o <- LazyHTML.query(w, ~s(input[name="_bp_rt_owner[]"])),
          into: %{} do
        was = one(hidden, "name")
        value = one(o, "value")

        case Jason.decode!(value) do
          [^was | rest] -> {value, Jason.encode!([one(w, "data-pt-subfield") | rest])}
          _ -> {value, value}
        end
      end

    for o <- LazyHTML.query(doc, ~s(input[name="_bp_rt_owner[]"])) do
      value = one(o, "value")
      Map.get(renamed, value, value)
    end
  end

  defp hidden_names(doc) do
    for w <- LazyHTML.query(doc, "#editor-form [data-pt-subfield]"),
        hidden <- LazyHTML.query(w, ~s(input[id^="bp-rt-hidden-"])),
        into: %{},
        do: {one(hidden, "id"), one(w, "data-pt-subfield")}
  end

  defp parse(view), do: view |> render() |> LazyHTML.from_fragment()
  defp one(node, attr), do: List.first(LazyHTML.attribute(node, attr))
end
