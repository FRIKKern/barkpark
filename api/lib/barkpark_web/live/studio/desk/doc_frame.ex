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
      where it names one (`Desk.Fieldsets`): a set is its legend over all
      its fields;
    * a v1 object is one block: the editor draws it as read-only JSON in a
      box, with no inputs inside.

  Left out: a field with `hidden: true`, and one with a `visibleWhen` (its
  condition reads the document, which is not read yet). The rows stop at
  `@max_rows`, and before what the frame cannot place where the editor will:
  a field whose type has no bone (`kind/1` is nil: its input's height is not
  known, as a composite's, an `arrayOf`'s or a colour's), a fieldset that
  folds, sets its fields in columns or holds such a field. Each bone is as
  tall as the editor's input for that type when empty.
  The tab strip is the schema's groups that hold a field this shape shows,
  as `Desk.FieldGroups.shown/2` draws them.

  `frame/1` draws the shape with the editor's own markup and classes: the
  title bar, `.editor-body`, `.editor-meta`, `.bp-tab-bar`, `.editor-field`,
  `fieldset.fieldset-group`. The editor's rules (`Desk.DocStyle`,
  `Desk.Fieldsets.css/0`) size the frame too, so each label sits where the
  editor's will (task-701530cce0789b8f piece 3; the probe's `form` check).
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
  # A set's legend counts as a row.
  @max_rows 12

  @type kind :: :line | :date | :text | :rich | :box | :rows | :chip | :switch | :block
  @type field_row :: %{label: String.t(), kind: kind()}
  @type set_row :: %{label: String.t(), kind: :set, rows: [field_row()]}
  @type t :: %{title: String.t(), tabs: [String.t()], rows: [field_row() | set_row()]}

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
      if Editor.title_input?(schema), do: [row(Editor.title_label(schema), :line)], else: []

    rows =
      fields
      |> Fieldsets.entries(Fieldsets.of(schema, true))
      |> Enum.take_while(&placed?/1)
      |> Enum.map(&entry_row/1)

    %{
      title: to_string(schema_title(schema) || schema_name(schema) || ""),
      tabs: tabs(schema, fields),
      rows: cap(title ++ rows, @max_rows)
    }
  end

  defp schema_title(%{title: title}), do: title
  defp schema_title(%{"title" => title}), do: title
  defp schema_title(_schema), do: nil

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
  The frame a document pane loads in, in the editor's own markup: the title
  bar (the document's title and the Editor and JSON views), the type's name
  over the big title, the tab strip, and each row's label over its bone. The
  server's held pane draws it with the document's title (`PaneComponent`);
  the list pane keeps it, titles as bones, in a `<template>` for the frame
  `bp-desk.js` draws at the click, which writes the row's title in
  (`data-frame-title`), so the two are the same markup.
  """
  attr :shape, :map, required: true
  attr :title, :string, default: nil

  def frame(assigns) do
    ~H"""
    <div class="dk-skeleton dk-docframe" aria-hidden="true">
      <div class="doc-title-bar dk-title-bar">
        <div class="title-row">
          <span class="title"><span class={!@title && "dk-bone"} data-frame-title>{@title}</span></span>
        </div>
        <div class="view-tabs">
          <span class="is-on">{gettext("Editor")}</span><span>{gettext("JSON")}</span>
        </div>
      </div>
      <div class="editor-body editor-panel-main">
        <div class="editor-meta dk-form-head">
          <div class="dk-kind">{@shape.title}</div>
          <div class="dk-big-title">
            <span class={!@title && "dk-bone"} data-frame-title>{@title}</span>
          </div>
        </div>
        <div :if={@shape.tabs != []} class="bp-tab-bar">
          <span class="bp-tab is-active"><span class="bp-tab-label">{gettext("All fields")}</span></span>
          <span :for={tab <- @shape.tabs} class="bp-tab"><span class="bp-tab-label">{tab}</span></span>
        </div>
        <%= for row <- @shape.rows do %>
          <fieldset :if={row.kind == :set} class="fieldset-group" data-kind="set">
            <legend><span>{row.label}</span></legend>
            <div class="fieldset"><.field :for={inner <- row.rows} row={inner} /></div>
          </fieldset>
          <.field :if={row.kind != :set} row={row} />
        <% end %>
      </div>
    </div>
    """
  end

  attr :row, :map, required: true

  defp field(assigns) do
    ~H"""
    <div class="editor-field dk-docframe-row" data-kind={@row.kind}>
      <span class="editor-field-label">{@row.label}</span>
      <span class={["dk-bone", "dk-docframe-#{@row.kind}"]}></span>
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
  The bone a field draws, by its type; `nil` for a type whose empty input's
  height the frame does not know (measured in the desk's editor).
  """
  @spec kind(map()) :: kind() | nil
  # A portableDocument has no input of its own: the editor gives it the
  # plain text input.
  def kind(%{"type" => type})
      when type in ~w(string slug number url email select geopoint file portableDocument),
      do: :line

  def kind(%{"type" => type}) when type in ~w(date datetime), do: :date
  def kind(%{"type" => "text"}), do: :text
  def kind(%{"type" => type}) when type in ~w(richText portableText), do: :rich

  # An array with a layout of its own (tags, a grid) is not the plain list.
  def kind(%{"type" => "array", "options" => %{"layout" => _}}), do: nil

  def kind(%{"type" => "array"} = field) do
    of = List.wrap(field["of"])
    blocks = Enum.count(of, &match?(%{"type" => "block"}, &1))

    cond do
      blocks == 0 -> :rows
      blocks == length(of) -> :rich
      # Blocks with other members: not measured.
      true -> nil
    end
  end

  def kind(%{"type" => "image"}), do: :box
  def kind(%{"type" => "reference"}), do: :chip
  def kind(%{"type" => "boolean"}), do: :switch
  # A v1 object is read-only JSON in a box (`FieldInputs.input/1`).
  def kind(%{"type" => "object"}), do: :block
  def kind(_field), do: nil

  # A field whose showing is known without the document.
  defp known?(field),
    do: not FieldVisibility.hidden?(field) and visible_when(field) == nil

  defp visible_when(field),
    do: field["visibleWhen"] || (is_map(field[:raw]) && field[:raw]["visibleWhen"]) || nil

  # What the frame can draw where the editor will: a field with a bone, a set
  # open, in one column, of such fields.
  defp placed?({:set, set, members}) do
    options = if is_map(set["options"]), do: set["options"], else: %{}

    not Fieldsets.folds?(options) and not Map.has_key?(options, "columns") and
      Enum.all?(members, &kind/1)
  end

  defp placed?({:field, field}), do: kind(field) != nil

  defp entry_row({:field, field}), do: row(label(field), kind(field))

  defp entry_row({:set, set, members}) do
    %{
      label: to_string(set["title"] || set["name"] || ""),
      kind: :set,
      rows: for(field <- members, do: row(label(field), kind(field)))
    }
  end

  # The first `max` rows, a set's legend and each of its fields counted.
  defp cap([], _max), do: []
  defp cap(_rows, max) when max <= 0, do: []

  defp cap([%{kind: :set, rows: inner} = set | rest], max),
    do: [%{set | rows: Enum.take(inner, max - 1)} | cap(rest, max - 1 - length(inner))]

  defp cap([row | rest], max), do: [row | cap(rest, max - 1)]

  # The groups the editor draws a tab for: those that hold a shown field.
  defp tabs(schema, fields) do
    for group <- StudioComponents.schema_groups(schema),
        Enum.any?(fields, &FieldGroups.in_group?(&1, group["name"])),
        do: group["title"] || group["name"]
  end

  defp label(field), do: field["title"] || field["name"]

  defp row(label, kind), do: %{label: to_string(label || ""), kind: kind}

  defp fields(%{fields: fields}) when is_list(fields), do: fields
  defp fields(%{"fields" => fields}) when is_list(fields), do: fields
  defp fields(_schema), do: []
end
