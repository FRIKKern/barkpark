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
    * a v1 object or array is one block: the editor draws it as read-only
      JSON in a box, with no inputs inside;
    * a composite is its legend over a label and a line per sub-field, in
      the editor's own fieldset (task-3fe7fa7e658c88ab).

  Left out: a field with `hidden: true`, and one with a `visibleWhen` (its
  condition reads the document, which is not read yet). The rows stop at
  `@max_rows`, and before what the frame cannot place where the editor will:
  a field whose type has no bone (`kind/1` is nil: its input's height is not
  known, as an `arrayOf`'s or a colour's), a composite with anything but
  plain string sub-fields in one open fieldset (`composite?/1`), a fieldset
  that folds, sets its fields in columns or holds such a field. Each bone is
  as tall as the editor's input for that type when empty. A codelist's is
  its flat `<select>`'s: the frame does not read the list, so a long list's
  combobox or tree picker is drawn the same.
  The tab strip is the schema's groups that hold a field this shape shows,
  as `Desk.FieldGroups.shown/2` draws them.

  `frame/1` draws the shape with the editor's own markup and classes: the
  title bar, `.editor-body`, `.editor-meta`, `.bp-tab-bar`, `.editor-field`,
  `fieldset.fieldset-group`, `fieldset.bp-field-composite`. The editor's rules (`Desk.DocStyle`,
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

  @type kind ::
          :line
          | :date
          | :text
          | :rich
          | :box
          | :media
          | :chip
          | :codelist
          | :localized
          | :switch
          | :block
  @type field_row :: %{label: String.t(), kind: kind()}
  @type set_row :: %{label: String.t(), kind: :set | :composite, rows: [field_row()]}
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
          <.composite :if={row.kind == :composite} row={row} />
          <.field :if={row.kind not in [:set, :composite]} row={row} />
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

  # The editor's composite (`CompositeField`): its legend, then each
  # sub-field's label over its input.
  attr :row, :map, required: true

  defp composite(assigns) do
    ~H"""
    <div class="editor-field editor-field-self-titled dk-docframe-row" data-kind="composite">
      <fieldset class="bp-field bp-field-composite">
        <legend class="bp-field-title">{@row.label}</legend>
        <div class="bp-field-body">
          <div :for={sub <- @row.rows} class="bp-subfield">
            <span class="bp-field-label">{sub.label}</span>
            <span class="dk-bone dk-docframe-sub"></span>
          </div>
        </div>
      </fieldset>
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
  # A portableDocument has no input of its own, nor has a portableText the
  # editor is handed as is (a stored one is a richText): the editor gives
  # them the plain text input.
  def kind(%{"type" => type})
      when type in ~w(string slug number url email select geopoint file portableDocument portableText),
      do: :line

  def kind(%{"type" => type}) when type in ~w(date datetime), do: :date
  def kind(%{"type" => "text"}), do: :text
  def kind(%{"type" => "richText"}), do: :rich

  # An array with a block member is stored as a richText
  # (`RichTextFormat.normalise_field/1`). Any other v1 array, and a v1
  # object, is read-only JSON in a box (`FieldInputs.input/1`).
  def kind(%{"type" => "array"} = field) do
    if Enum.any?(List.wrap(field["of"]), &match?(%{"type" => "block"}, &1)),
      do: :rich,
      else: :block
  end

  def kind(%{"type" => "object"}), do: :block
  def kind(%{"type" => "image"}), do: :box
  # The media picker (`bp-media-picker`), not the reference picker.
  def kind(%{"type" => "reference", "refType" => "mediaAsset"}), do: :media
  def kind(%{"type" => "reference"}), do: :chip
  def kind(%{"type" => "codelist"}), do: :codelist
  def kind(%{"type" => "boolean"}), do: :switch

  # A plain one's language tabs over one textarea (`LocalizedTabs`). With no
  # language it is its legend alone; a rich one draws a rich text editor.
  def kind(%{"type" => "localizedText"} = field) do
    if match?([_ | _], field["languages"]) and field["format"] in [nil, "plain"],
      do: :localized
  end

  def kind(_field), do: nil

  # A field whose showing is known without the document.
  defp known?(field),
    do:
      not FieldVisibility.hidden?(field) and visible_when(field) == nil and
        FieldVisibility.hidden_condition(field) == nil

  defp visible_when(field),
    do: field["visibleWhen"] || (is_map(field[:raw]) && field[:raw]["visibleWhen"]) || nil

  # What the frame can draw where the editor will: a field with a bone, a set
  # open, in one column, of such fields.
  defp placed?({:set, set, members}) do
    options = if is_map(set["options"]), do: set["options"], else: %{}

    not Fieldsets.folds?(options) and not Map.has_key?(options, "columns") and
      Enum.all?(members, &kind/1)
  end

  defp placed?({:field, field}), do: kind(field) != nil or composite?(field)

  # A composite the frame draws as `CompositeField` will: open, at the top
  # level, with no tabs, no description and only plain string sub-fields
  # (each a label over a `bp-input`). A read-only one is drawn as a labelled
  # row to a reader who is not an admin.
  defp composite?(%{"type" => "composite", "fields" => [_ | _] = subs} = field) do
    not Fieldsets.folds?(Fieldsets.options(field)) and field["readOnly"] != true and
      blank?(field["description"]) and List.wrap(field["groups"]) == [] and
      Enum.all?(subs, &plain_sub?/1)
  end

  defp composite?(_field), do: false

  defp plain_sub?(%{"type" => "string"} = sub),
    do: known?(sub) and blank?(sub["description"]) and sub["onix"] == nil

  defp plain_sub?(_sub), do: false

  defp blank?(text), do: text in [nil, ""]

  defp entry_row({:field, %{"type" => "composite"} = field}) do
    %{
      label: to_string(label(field)),
      kind: :composite,
      rows: for(sub <- field["fields"], do: row(sub_label(sub), :line))
    }
  end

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

  defp cap([%{kind: kind, rows: inner} = set | rest], max) when kind in [:set, :composite],
    do: [%{set | rows: Enum.take(inner, max - 1)} | cap(rest, max - 1 - length(inner))]

  defp cap([row | rest], max), do: [row | cap(rest, max - 1)]

  # The groups the editor draws a tab for: those that hold a shown field.
  defp tabs(schema, fields) do
    for group <- StudioComponents.schema_groups(schema),
        Enum.any?(fields, &FieldGroups.in_group?(&1, group["name"])),
        do: group["title"] || group["name"]
  end

  defp label(field), do: field["title"] || field["name"]

  # A sub-field's label, as `CompositeField` names it.
  defp sub_label(%{"title" => title}) when is_binary(title) and title != "", do: title

  defp sub_label(sub) do
    (sub["name"] || "")
    |> String.replace(~r/[_\-]+/, " ")
    |> String.split(" ", trim: true)
    |> Enum.map_join(" ", &String.capitalize/1)
  end

  defp row(label, kind), do: %{label: to_string(label || ""), kind: kind}

  defp fields(%{fields: fields}) when is_list(fields), do: fields
  defp fields(%{"fields" => fields}) when is_list(fields), do: fields
  defp fields(_schema), do: []
end
