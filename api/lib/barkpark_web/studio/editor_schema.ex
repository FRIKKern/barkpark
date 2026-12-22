defmodule BarkparkWeb.Studio.EditorSchema do
  @moduledoc """
  The schema the Studio editor works from, made from the stored one when a
  document opens (`Shared.rebuild_panes/1`).

  1. A content plugin's chrome in the Studio language
     (`PluginSchemaCopy.localize/1`).
  2. An array declared with a LIST of one plain-value member,
     `"of" => [%{"type" => "string"}]` (Sanity's shape), reads as the single
     member, `"of" => %{"type" => "string"}` (task-7655868c8b346c43).

  3. A rich text whose stored value is an HTML string that cannot be Portable
     Text without losing something (a table, an image; `Content.HtmlString`)
     reads as a long text, `"type" => "text"`, at the top level and in an object
     (`html_texts/3`, task-17e71e1567aa0ab3). The person edits its HTML in the
     field every long text has, with all that field does when two people type,
     when a save is refused and when the page is drawn again; the rich text
     editor would draw it without the table and save it so. The field keeps its
     own declaration beside it (`stored/1`).

  The editor reads a list-shaped `of` as several named OBJECT members, each
  row a map with `_type` and `_key`. A list of one `string` is not that: its
  rows are plain strings. Read as objects, "Add item" made the row
  `{"_key": …, "_type": "string"}`, drawn read-only with no input, and saved
  that object where a string belongs. Rows already holding strings were
  read-only too.

  Only the editor's copy changes: the stored schema, the stored documents and
  every other reader of the schema keep the list. A member that is an object,
  a reference, an image or a named type is left alone, and so is a list of
  two or more members.
  """

  alias Barkpark.Content.Forms.HtmlStrings
  alias Barkpark.Content.HtmlString
  alias BarkparkWeb.Studio.PluginSchemaCopy

  # On a long text that stands for a rich text: that rich text's declaration.
  @rich "__rich_text"

  # The member types whose rows are plain values, one input each.
  @plain ~w(string text number boolean url email date datetime)

  @doc "The editor's schema for a stored `schema` (nil stays nil)."
  def load(%{fields: fields} = schema) when is_list(fields) do
    schema = PluginSchemaCopy.localize(schema)
    %{schema | fields: Enum.map(schema.fields || [], &field/1)}
  end

  def load(schema), do: PluginSchemaCopy.localize(schema)

  @doc """
  `schema` for a document that holds `content` (rule 3). A text shown as its
  HTML stays so while the page is open, also when its last table was taken out,
  so the field is not another one under the person's caret; it is a rich text
  again when the store holds blocks for it. `unsaved` are the top-level fields
  with words not saved yet: such a one is left as it is drawn.
  """
  @spec html_texts(map() | nil, map() | nil, Enumerable.t()) :: map() | nil
  def html_texts(schema, content, unsaved \\ [])

  def html_texts(%{fields: fields} = schema, %{} = content, unsaved) when is_list(fields) do
    fields =
      Enum.map(fields, fn
        %{"name" => name} = field -> html_text(field, Map.get(content, name), name in unsaved)
        field -> field
      end)

    if fields == schema.fields, do: schema, else: %{schema | fields: fields}
  end

  def html_texts(schema, _content, _unsaved), do: schema

  defp html_text(%{@rich => _} = field, _value, true), do: field

  defp html_text(%{@rich => rich} = field, value, false),
    do: if(is_binary(value) or is_nil(value), do: field, else: rich)

  defp html_text(%{"type" => "richText"} = field, value, _unsaved?) do
    if HtmlStrings.string?(field, value) and HtmlString.lossy?(value, field),
      do:
        field
        |> Map.drop(["format", "editor", "blocks"])
        |> Map.merge(%{"type" => "text", @rich => field}),
      else: field
  end

  defp html_text(%{"type" => "composite", "fields" => subs} = field, %{} = value, unsaved?)
       when is_list(subs) do
    subs =
      Enum.map(subs, fn
        %{"name" => name} = sub -> html_text(sub, Map.get(value, name), unsaved?)
        sub -> sub
      end)

    Map.put(field, "fields", subs)
  end

  defp html_text(field, _value, _unsaved?), do: field

  @doc "Whether `field` is a long text that stands for a rich text."
  @spec html_text?(term()) :: boolean()
  def html_text?(field), do: is_map(field) and is_map_key(field, @rich)

  @doc "`schema` with each such field as it is declared, for another version of the document."
  @spec stored(map() | nil) :: map() | nil
  def stored(%{fields: fields} = schema) when is_list(fields),
    do: %{schema | fields: Enum.map(fields, &declared/1)}

  def stored(schema), do: schema

  defp declared(%{@rich => rich}), do: rich

  defp declared(%{"type" => "composite", "fields" => subs} = field) when is_list(subs),
    do: Map.put(field, "fields", Enum.map(subs, &declared/1))

  defp declared(field), do: field

  @doc false
  def field(%{"type" => "arrayOf", "of" => [%{"type" => type} = member]} = field)
      when type in @plain and not is_map_key(member, "fields"),
      do: Map.put(field, "of", member)

  def field(%{} = field) do
    field
    |> nested("fields")
    |> nested("of")
  end

  def field(other), do: other

  defp nested(field, key) do
    case Map.get(field, key) do
      list when is_list(list) -> Map.put(field, key, Enum.map(list, &field/1))
      %{} = one -> Map.put(field, key, field(one))
      _ -> field
    end
  end
end
