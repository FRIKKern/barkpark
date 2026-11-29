defmodule BarkparkWeb.Studio.Desk.DocFrame do
  @moduledoc """
  The shape of a document type's form, for the frame a desk document pane
  loads in (task-701530cce0789b8f, `/papers/desk-schema-skeleton`).

  The schema is known before the document is read, so the pane can show the
  form's own field labels, in the order the editor draws them, each over a
  bone shaped like its input, in place of generic list-row bones.

  `shape/1` is that form, read from the schema alone:

    * the synthetic Title row, when the editor draws one
      (`Editor.title_input?/1`, labelled as `Editor.title_label/1`);
    * then every field the editor's All fields tab shows (the desk opens a
      document there: `nav_group` nil), in schema order, inside its fieldset
      where it names one (`Desk.Fieldsets`);
    * a fieldset or a v2 composite is its title, then its first fields, one
      level in: the editor draws both as a fieldset with an input per field;
    * a v1 object is one block: the editor draws it as read-only JSON, with
      no inputs inside.

  Left out: a field with `hidden: true`, and one with a `visibleWhen`. Its
  condition reads the document, which is not read yet; the editor may add
  it below, which grows the form and never moves the rows above it. The rows
  stop at `@max_rows`. The tab strip is the schema's groups that hold a field
  this shape shows, as `Desk.FieldGroups.shown/2` draws them.
  """

  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  alias Barkpark.Content
  alias Barkpark.Content.FieldVisibility
  alias BarkparkWeb.Studio.Desk.FieldGroups
  alias BarkparkWeb.Studio.Desk.Fieldsets
  alias BarkparkWeb.StudioComponents
  alias BarkparkWeb.StudioComponents.Editor

  # Enough to fill a pane; a long schema's rest is below the fold anyway.
  @max_rows 12
  # A composite's or a fieldset's first fields.
  @max_inner 2

  @type kind :: :line | :text | :rich | :box | :rows | :chip | :switch | :block | :group
  @type row :: %{label: String.t(), kind: kind(), depth: 0 | 1}
  @type t :: %{tabs: [String.t()], rows: [row()]}

  @doc """
  The form a document of `schema` loads in. `nil` for no schema, and for a
  type that opens its own editor in place of the form
  (`PaneBuilder.build_editor/6`): a paper or a session, a sheet, a graph, the
  media explorer. Those load in the generic bones.
  """
  @spec shape(map() | nil) :: t() | nil
  def shape(nil), do: nil

  def shape(schema) do
    if own_editor?(schema_name(schema)), do: nil, else: form_shape(schema)
  end

  defp own_editor?(name), do: Content.blocks_type?(name) or name in ~w(sheet graph mediaAsset)

  defp schema_name(%{name: name}), do: name
  defp schema_name(%{"name" => name}), do: name
  defp schema_name(_schema), do: nil

  defp form_shape(schema) do
    fields =
      schema
      |> fields()
      |> Enum.reject(&(&1["name"] == "title"))
      |> Enum.filter(&known?/1)

    title =
      if Editor.title_input?(schema), do: [row(Editor.title_label(schema), :line, 0)], else: []

    rows =
      fields
      |> Fieldsets.entries(Fieldsets.of(schema, true))
      |> Enum.flat_map(&entry_rows/1)

    %{
      tabs: tabs(schema, fields),
      rows: Enum.take(title ++ rows, @max_rows)
    }
  end

  @doc """
  Every type's shape, by type name, from the dataset's schemas in `scope`:
  the read `ListMenu.menus/2` makes when the desk is built.
  """
  @spec shapes(String.t(), keyword()) :: %{String.t() => t()}
  def shapes(dataset, scope) do
    for schema <- Content.list_schemas(dataset, scope),
        into: %{},
        do: {schema.name, shape(schema)}
  end

  @doc """
  The frame a document pane loads in: the tab strip and each row's label over
  its bone, drawn with the editor's own classes (`bp-tab-bar`, `editor-field`)
  so it sits where the form will. The server's held pane draws it
  (`PaneComponent`); the list pane keeps it in a `<template>` for the frame
  `bp-desk.js` draws at the click, so the two are the same markup.
  """
  attr :shape, :map, required: true

  def frame(assigns) do
    ~H"""
    <div class="dk-skeleton dk-docframe" aria-hidden="true">
      <div :if={@shape.tabs != []} class="bp-tab-bar dk-docframe-tabs">
        <span class="bp-tab is-active"><span class="bp-tab-label">{gettext("All fields")}</span></span>
        <span :for={tab <- @shape.tabs} class="bp-tab"><span class="bp-tab-label">{tab}</span></span>
      </div>
      <div
        :for={row <- @shape.rows}
        class={["editor-field", "dk-docframe-row", row.depth == 1 && "dk-docframe-in"]}
        data-kind={row.kind}
      >
        <span class="editor-field-label">{row.label}</span>
        <span :if={row.kind != :group} class={["dk-bone", "dk-docframe-#{row.kind}"]}></span>
      </div>
    </div>
    """
  end

  @doc "A list pane's copy of a row type's frame, for `bp-desk.js`."
  attr :type, :string, required: true
  attr :shape, :map, default: nil

  def template(assigns) do
    ~H"""
    <template :if={@shape} data-desk-doc-frame={@type}>
      <.frame shape={@shape} />
    </template>
    """
  end

  @doc """
  The bone a field draws, by its type, as the editor draws that type's input.
  A `portableDocument` has no input of its own: the editor gives it the plain
  text input, so it is a `:line`, the fallback.
  """
  @spec kind(map()) :: kind()
  def kind(%{"type" => "text"}), do: :text
  def kind(%{"type" => type}) when type in ~w(richText portableText), do: :rich

  def kind(%{"type" => "array", "of" => of}) when is_list(of),
    do: if(block?(of), do: :rich, else: :rows)

  def kind(%{"type" => type}) when type in ~w(array arrayOf), do: :rows
  def kind(%{"type" => type}) when type in ~w(image file), do: :box
  def kind(%{"type" => type}) when type in ~w(reference crossDatasetReference), do: :chip
  def kind(%{"type" => "boolean"}), do: :switch
  # A v2 composite is a fieldset of its sub-fields' inputs (`CompositeField`).
  def kind(%{"type" => "composite"}), do: :group
  # A v1 object is read-only JSON in a box (`FieldInputs.input/1`).
  def kind(%{"type" => "object"}), do: :block
  def kind(_field), do: :line

  # A field whose showing is known without the document.
  defp known?(field),
    do: not FieldVisibility.hidden?(field) and visible_when(field) == nil

  defp visible_when(field),
    do: field["visibleWhen"] || (is_map(field[:raw]) && field[:raw]["visibleWhen"]) || nil

  defp entry_rows({:field, field}) do
    case kind(field) do
      :group -> [row(label(field), :group, 0) | inner(field["fields"])]
      kind -> [row(label(field), kind, 0)]
    end
  end

  defp entry_rows({:set, set, members}),
    do: [row(set["title"] || set["name"], :group, 0) | inner(members)]

  defp inner(fields) do
    fields
    |> List.wrap()
    |> Enum.filter(&(is_map(&1) and known?(&1)))
    |> Enum.take(@max_inner)
    |> Enum.map(fn field ->
      kind = kind(field)
      row(label(field), if(kind == :group, do: :line, else: kind), 1)
    end)
  end

  # The groups the editor draws a tab for: those that hold a shown field.
  defp tabs(schema, fields) do
    for group <- StudioComponents.schema_groups(schema),
        Enum.any?(fields, &FieldGroups.in_group?(&1, group["name"])),
        do: group["title"] || group["name"]
  end

  defp block?(of), do: Enum.any?(of, &match?(%{"type" => "block"}, &1))

  defp label(field), do: field["title"] || field["name"]

  defp row(label, kind, depth), do: %{label: to_string(label || ""), kind: kind, depth: depth}

  defp fields(%{fields: fields}) when is_list(fields), do: fields
  defp fields(%{"fields" => fields}) when is_list(fields), do: fields
  defp fields(_schema), do: []
end
