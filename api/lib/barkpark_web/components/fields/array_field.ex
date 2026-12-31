defmodule BarkparkWeb.Components.Fields.ArrayField do
  @moduledoc """
  HEEx form component for v2 `arrayOf` field type
  (masterplan-20260425-085425, Phase 0 line 55, Decision 13).

  Renders one row per element using the element's field component. Per
  Decision 13, ordered arrays expose **up/down buttons (NO drag)** for
  reordering; unordered arrays hide them. Add and remove buttons are
  always present.

  All reorder events are pure server round-trips: buttons emit `phx-click`
  with `phx-value-action` (`move_up` / `move_down` / `add_row` / `remove_row`)
  and `phx-value-index`. The parent LiveView handles them via the helpers
  exposed below — `move_up/2`, `move_down/2`, `add_row/2`, `remove_row/2`.
  No JS hook, no Sortable.js (Decision 13 explicitly defers drag to v2).

  ## Assigns

    * `:field` (required) — `%Field{type: "arrayOf"}`
    * `:value` — list (defaults to `[]`)
    * `:errors` — `%{integer_index => [error_message, ...] | %{...}}`
    * `:on_change` — `phx-change` event name for inputs
    * `:on_reorder` — `phx-click` event name for up/down/add/remove buttons
      (defaults to `"array_op"`)
    * `:plugin_name` — codelist plugin scope (optional)
    * `:path` — dotted path prefix (optional)
    * `:readonly` — disable add/remove/reorder buttons and pass-through to
      element renderers (defaults to `false`).
  """

  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  alias BarkparkWeb.Components.Fields.{
    ArrayItemDialog,
    ArrayItemMenu,
    ArrayRefRow,
    ArrayStringRow,
    CodelistField,
    CompositeField,
    DomId,
    LocalizedTextField,
    ObjectForm,
    TagsField
  }

  alias BarkparkWeb.Studio.StudioLive.Handlers.LanguageRows
  alias BarkparkWeb.Studio.StudioLive.Handlers.RowAt
  alias BarkparkWeb.Studio.StudioLive.Handlers.RowDrew

  attr :field, :map, required: true
  attr :value, :list, default: []
  attr :errors, :map, default: %{}
  # Gyldendal parity E1.11 — warning subtree, same shape as `:errors`.
  attr :warnings, :map, default: %{}
  attr :on_change, :string, default: nil
  attr :switch_doc, :string, default: nil
  attr :id_segments, :list, default: []
  attr :on_reorder, :string, default: "array_op"
  attr :plugin_name, :string, default: "core"
  attr :path, :string, default: ""
  attr :readonly, :boolean, default: false

  attr :read_doc, :boolean,
    default: false,
    doc: "a read-only document's array (#26963): each item's menu offers Copy only"

  # Picker context (tsk-dossier-ref-picker): reference rows mount the same
  # bp-reference-picker / bp-media-picker Web Components the top-level
  # FieldInputs use, so they need the dataset, the scoped-surface URL
  # prefix, and (for media uploads) the bearer token. Defaults keep every
  # caller that predates the attrs rendering flat + tokenless.
  attr :dataset, :string, default: "production"
  attr :scope_prefix, :string, default: ""
  attr :api_token_raw, :string, default: ""
  # The document root, handed to each item's composite for `visibleWhen`
  # (task-9905a69475b1ff3b); the item itself is the "parent" scope.
  attr :root, :map, default: nil
  # `RowMounts`: the counts a row rich text editor's wrapper id carries.
  attr :row_mounts, :map, default: %{}
  # Optional `phx-target` for the reorder/add/remove buttons. Defaults to nil —
  # buttons then bubble to the enclosing LiveView (StudioLive). When a
  # `Phoenix.LiveComponent.CID` is passed (e.g. `@myself` from PaperFieldBlock),
  # the buttons target that component so their `phx-click` events route there
  # instead of the parent LiveView.
  attr :target, :any, default: nil
  # This array's bare field path (`links`), in the desk only: its rows list
  # (for an array of options, the box of checkboxes) then carries
  # `id="links"`, the element Sanity's Studio names by the path. nil adds no id.
  attr :id_base, :string, default: nil
  # The desk's titles of the documents the items point at, by id
  # (`Desk.ItemRefs`): an item preview's reference reads as its title.
  attr :ref_titles, :map, default: %{}
  # The desk's reads of those targets, by id (`Refs.targets/3`), and how a
  # row of an array of references opens its target (`fn id, type, item_path
  # -> path`), nil outside a desk pane (`ArrayRefRow`).
  attr :ref_targets, :map, default: %{}
  attr :ref_link, :any, default: nil

  def array_field(assigns) do
    cond do
      untyped?(assigns.field) -> read_only_list(assigns)
      typed_members?(assigns.field) -> typed_list(assigns)
      # `options.layout: "tags"` in the desk: one input, Enter adds (`TagsField`).
      TagsField.tags?(assigns) -> TagsField.tags_field(assigns)
      select_list?(assigns.field) -> select_list(assigns)
      true -> row_list(assigns)
    end
  end

  # Several named member types (`field.of_types`, Sanity's page-builder
  # array, such as `page.landingPageSections`). Each row opens in the form of
  # the member its `_type` names (`ObjectForm`), with `_type` and `_key` as
  # hidden inputs beside the fields. Rows move up and down, are removed, and
  # "Add item" asks which member to add (task-e24e33a2a1a4fe10). A row whose
  # `_type` names no declared member shows its JSON and is saved unchanged.
  defp typed_list(%{field: %{of_types: types}} = assigns) do
    path = assigns[:path] || ""

    assigns =
      assigns
      |> Map.put_new(:value, [])
      |> Map.put_new(:errors, %{})
      |> Map.put_new(:warnings, %{})
      |> Map.put_new(:on_change, nil)
      |> Map.put_new(:on_reorder, "array_op")
      |> Map.put_new(:plugin_name, "core")
      |> Map.put_new(:readonly, false)
      |> Map.put_new(:target, nil)
      |> Map.put_new(:id_base, nil)
      |> Map.put(:path, path)
      |> Map.put(:title, title_for(assigns.field))
      |> Map.put(:description, CompositeField.description_for(assigns.field))
      |> Map.put(:ordered?, true)
      |> Map.put(
        :rows,
        typed_rows(assigns, types, assigns[:value] || [], path, item_path(assigns, path))
      )
      |> Map.put(:members, member_choices(assigns.field, types))
      |> then(&Map.put(&1, :dom_id, array_dom_id(&1)))

    ~H"""
    <fieldset class="bp-field bp-field-array" data-field-type="arrayOf" data-typed-array
              id={@dom_id} data-field-name={@field.name} data-array-path={@path != "" && @path}>
      <legend class="bp-field-title"><%= @title %></legend>
      <p :if={@description} class="bp-field-description"><%= @description %></p>
      <ol class="bp-array-rows" id={@id_base}>
        <li :for={row <- @rows} class="bp-array-row bp-array-row-item" data-row-index={row.idx}
            data-member-type={row.type} data-row-key={row.key}>
          <div class="bp-array-row-body">
            <.item_row
              item={row.member}
              idx={row.idx}
              preview={row.preview}
              open={row.fresh? or row_findings?(assigns, row.idx)}
              finding={row_findings?(assigns, row.idx)}
              row_id={row.row_id}
              body={
                ObjectForm.object_form(%{
                  member: row.member,
                  value: row.value,
                  path: row.path,
                  errors: row_subfield_errors(@errors, row.idx),
                  warnings: row_subfield_errors(@warnings, row.idx),
                  on_change: @on_change,
                  on_reorder: @on_reorder,
                  target: @target,
                  plugin_name: @plugin_name,
                  readonly: @readonly,
                  dataset: assigns[:dataset] || "production",
                  scope_prefix: assigns[:scope_prefix] || "",
                  api_token_raw: assigns[:api_token_raw] || "",
                  root: assigns[:root],
                  switch_doc: assigns[:switch_doc],
                  id_segments: row.id_segments,
                  row_mounts: assigns[:row_mounts] || %{}
                })
              }
            />
          </div>
          <div class="bp-array-row-actions">
            <button type="button" class="bp-array-btn bp-array-btn-up" phx-click={@on_reorder}
              phx-target={@target} phx-value-action="move_up" phx-value-field={@field.name}
              phx-value-path={@path} phx-value-index={row.idx} phx-value-key={row.key}
              disabled={@readonly or row.idx == 0} aria-label={gettext("Move up")}>▲</button>
            <button type="button" class="bp-array-btn bp-array-btn-down" phx-click={@on_reorder}
              phx-target={@target} phx-value-action="move_down" phx-value-field={@field.name}
              phx-value-path={@path} phx-value-index={row.idx} phx-value-key={row.key}
              disabled={@readonly or row.idx == length(@rows) - 1} aria-label={gettext("Move down")}>▼</button>
            <button type="button" class="bp-array-btn bp-array-btn-remove" phx-click={@on_reorder}
              phx-target={@target} phx-value-action="remove_row" phx-value-field={@field.name}
              phx-value-path={@path} phx-value-index={row.idx} phx-value-key={row.key}
              disabled={@readonly} aria-label={gettext("Remove row")}>×</button>
          </div>
          <%= for err <- row_errors(@errors, row.idx) do %>
            <span class="error" data-error-for-row={row.idx}><%= err %></span>
          <% end %>
          <%= for warn <- row_errors(@warnings, row.idx) do %>
            <span class="warning" role="note" data-warning-for-row={row.idx}><%= warn %></span>
          <% end %>
        </li>
      </ol>
      <p :if={@rows == []} class="bp-field-description"><%= gettext("No items") %></p>
      <details :if={!@readonly} class="bp-array-add-menu" data-add-member-menu>
        <summary class="bp-array-btn bp-array-btn-add">+ <%= gettext("Add item") %></summary>
        <ul class="bp-array-add-members" role="list">
          <li :for={m <- @members}>
            <button type="button" class="bp-array-add-member" phx-click={@on_reorder}
              phx-target={@target} phx-value-action="add_row" phx-value-field={@field.name}
              phx-value-path={@path} phx-value-member={m.name}
              data-member={m.name}><%= m.title %></button>
          </li>
        </ul>
      </details>
    </fieldset>
    """
  end

  # An array whose `of` names no type (`of: {"name": "w"}`, or not a map),
  # or whose `of` is a list of one member that names no type
  # (`of: [{"name": "w"}]`), or that has no `of` at all: what an item is
  # cannot be told, so the stored items are drawn as they are, read-only,
  # one chip each, as TanStack's `Fields.tsx` draws them
  # (task-04004b6d634dd535). Nothing is posted for it, so a save keeps what
  # the store holds. A field built in code with `of:` set beside a `raw`
  # that holds only a description stays typed: only a nil `of` counts.
  defp untyped?(field) do
    case subfield_attr(field, :raw) do
      %{"of" => [member]} ->
        not typed_member?(member)

      %{"of" => of} when not is_nil(of) and not is_list(of) ->
        not typed_member?(of)

      %{} = raw ->
        is_nil(raw["of"] || raw[:of]) and is_nil(Map.get(field, :of)) and
          not typed_members?(field)

      _ ->
        false
    end
  end

  defp typed_member?(of),
    do: is_map(of) and is_binary(Map.get(of, "type") || Map.get(of, :type))

  defp typed_members?(%{of_types: %{} = types}), do: map_size(types) > 0
  defp typed_members?(_field), do: false

  defp read_only_list(assigns) do
    assigns =
      assigns
      |> Map.put_new(:id_base, nil)
      |> Map.put_new(:path, "")
      |> Map.put(:title, title_for(assigns.field))
      |> Map.put(:description, CompositeField.description_for(assigns.field))
      |> then(&Map.put(&1, :dom_id, array_dom_id(&1)))
      |> Map.put(:items, assigns[:value] |> ticked() |> Enum.map(&item_text/1))

    ~H"""
    <fieldset class="bp-field bp-field-array bp-array-read-only" data-field-type="arrayOf"
              data-array-kind="read-only" id={@dom_id} data-field-name={@field.name}>
      <legend class="bp-field-title"><%= @title %></legend>
      <p :if={@description} class="bp-field-description"><%= @description %></p>
      <div id={@id_base} class="bp-array-read-only-items" aria-readonly="true">
        <span :for={item <- @items} class="tag"><%= item %></span>
      </div>
      <p class="bp-field-hint"><%= gettext("Read-only") %></p>
    </fieldset>
    """
  end

  defp item_text(value) when is_binary(value), do: value

  defp item_text(value) do
    case Jason.encode(value) do
      {:ok, json} -> json
      _ -> inspect(value)
    end
  end

  # An array of `select` values is Sanity's array of strings with
  # `options.list` (task-b8bce68623e758ae): one checkbox per option, with the
  # option's title, in option order. Every checkbox posts `<path>[]`, so the
  # form sends a list in option order; the leading hidden "" keeps the key in
  # the post when nothing is ticked, and `Content.Forms` drops it. A stored
  # value that is not an option is listed after the options, ticked and marked
  # invalid, so it stays until the editor unticks it. A stored value that is
  # not a list (one string, from an old bug) is drawn as a list of that one
  # value; nothing is written until the editor ticks.
  defp select_list(assigns) do
    options = choices(assigns.field)
    values = assigns[:value] |> ticked() |> Enum.map(&leaf_display/1)
    known = Enum.map(options, & &1.value)
    path = Map.get(assigns, :path, "")

    assigns =
      assigns
      |> Map.put_new(:readonly, false)
      |> Map.put_new(:on_change, nil)
      |> Map.put_new(:id_base, nil)
      |> Map.put(:title, title_for(assigns.field))
      |> Map.put(:description, CompositeField.description_for(assigns.field))
      |> Map.put(:path, path)
      |> then(&Map.put(&1, :dom_id, array_dom_id(&1)))
      |> Map.put(:options, Enum.map(options, &Map.put(&1, :checked, &1.value in values)))
      |> Map.put(:unknown, values |> Enum.reject(&(&1 in known or &1 == "")) |> Enum.uniq())
      |> Map.put(:grid, select_layout(assigns.field) == "grid")

    ~H"""
    <fieldset class="bp-field bp-field-array bp-select-list" data-field-type="arrayOf"
              data-array-kind="select" id={@dom_id} data-field-name={@field.name}>
      <legend class="bp-field-title"><%= @title %></legend>
      <p :if={@description} class="bp-field-description"><%= @description %></p>
      <input type="hidden" name={list_name(@path)} value="" />
      <div id={@id_base} class={"bp-select-list-options" <> if(@grid, do: " bp-select-list-grid", else: "")}>
        <label :for={o <- @options} class="bp-select-list-option">
          <input type="checkbox" name={list_name(@path)} value={o.value} checked={o.checked}
                 phx-change={@on_change} disabled={@readonly} />
          <span><%= o.label %></span>
        </label>
        <label :for={v <- @unknown} class="bp-select-list-option bp-select-list-invalid" data-invalid-value={v}>
          <input type="checkbox" name={list_name(@path)} value={v} checked aria-invalid="true"
                 phx-change={@on_change} disabled={@readonly} />
          <span><code><%= v %></code></span>
          <span class="error" role="note"><%= gettext("Not one of the options") %></span>
        </label>
      </div>
    </fieldset>
    """
  end

  defp ticked(nil), do: []
  defp ticked(values) when is_list(values), do: values
  defp ticked(%{} = map) when map_size(map) == 0, do: []
  defp ticked(value), do: [value]

  # The checkboxes' name. At the top level `doc[tags][]`. Inside an object
  # or an array row the path has a dotted part (`doc[obj].tags`), and
  # `Plug.Conn.Query.decode/1` reads `doc[obj].tags[]` as one key holding the
  # last tick only. So there the whole path goes in one bracket, dotted:
  # `doc[obj.tags][]`, `doc[rows.0.tags][]`, which decodes to a list, and
  # `StudioLive.Path.unmangle_params/1` gives it back its dotted name.
  defp list_name("doc[" <> rest = path) do
    if String.contains?(rest, ".") do
      dotted =
        rest
        |> String.replace("][", ".")
        |> String.replace("].", ".")
        |> String.trim_trailing("]")

      "doc[" <> dotted <> "][]"
    else
      path <> "[]"
    end
  end

  defp list_name(path), do: path <> "[]"

  defp select_list?(field) do
    case element_field(field) |> subfield_attr(:type) do
      "select" ->
        choices(field) != []

      # A missing `of` reads as strings here (`element_field/1`), not in TanStack.
      "string" ->
        subfield_attr(subfield_attr(field, :raw) || field, :of) != nil and
          is_list(string_list(field))

      _ ->
        false
    end
  end

  # The options of a checkbox list: an array of `select` values reads its
  # item's options; an array of strings reads `options.list` on the array,
  # as TanStack's `Fields.tsx` and Sanity draw it (task-5935f433650841be).
  defp choices(field) do
    item = element_field(field)

    case subfield_attr(item, :type) do
      "select" -> Barkpark.Content.SelectOptions.normalize(subfield_attr(item, :options))
      _string -> Barkpark.Content.SelectOptions.normalize(string_list(field))
    end
  end

  defp string_list(field) do
    case subfield_attr(field, :raw) || field do
      %{"options" => %{"list" => list}} -> list
      _ -> nil
    end
  end

  # Sanity's `options.layout` on the array ("grid" draws the options in columns).
  defp select_layout(field) do
    raw = subfield_attr(field, :raw) || %{}

    case raw do
      %{"layout" => layout} -> layout
      %{"options" => %{"layout" => layout}} -> layout
      _ -> nil
    end
  end

  defp row_list(assigns) do
    assigns =
      assigns
      |> Map.put_new(:value, [])
      |> Map.put_new(:errors, %{})
      |> Map.put_new(:warnings, %{})
      |> Map.put_new(:on_change, nil)
      |> Map.put_new(:on_reorder, "array_op")
      |> Map.put_new(:plugin_name, "core")
      |> Map.put_new(:path, "")
      |> Map.put_new(:readonly, false)
      |> Map.put_new(:target, nil)
      |> Map.put_new(:id_base, nil)
      |> Map.put(:title, title_for(assigns.field))
      |> Map.put(:description, CompositeField.description_for(assigns.field))
      |> Map.put(:rows, Enum.with_index(assigns[:value] || []))
      |> Map.put(:dup_keys, dup_keys(assigns[:value]))
      |> Map.put(:ordered?, !!assigns.field.ordered)
      |> Map.put(:progress, checklist_progress(assigns.field, assigns[:value]))

    assigns =
      assigns
      |> Map.put(:desk_items?, desk_items?(assigns))
      |> Map.put(:desk_strings?, desk_strings?(assigns))
      |> Map.put(:desk_refs?, desk_refs?(assigns))

    assigns =
      Map.put(
        assigns,
        :desk_rows?,
        assigns.desk_items? or assigns.desk_strings? or assigns.desk_refs?
      )

    assigns =
      Map.put(
        assigns,
        :typing,
        assigns.desk_items? && member_typing(element_field(assigns.field))
      )

    ~H"""
    <fieldset class="bp-field bp-field-array" data-field-type="arrayOf"
              id={array_dom_id(assigns)}
              data-field-name={@field.name} data-ordered={@ordered? && "true"}
              data-array-path={@desk_rows? && @path} data-desk-items={@desk_rows?}>
      <legend class="bp-field-title">
        <%= @title %><%= if @progress do %>
          <span class="bp-array-progress" data-met={@progress.met} data-total={@progress.total}><%= gettext("%{met}/%{total} met", met: @progress.met, total: @progress.total) %></span>
        <% end %>
      </legend>
      <p :if={@description} class="bp-field-description"><%= @description %></p>
      <ol class="bp-array-rows" id={@id_base} aria-describedby={@desk_rows? && help_id(assigns)}>
        <%= for {row_value, idx} <- @rows do %>
          <%= cond do %>
          <% @desk_items? -> %>
            <%= desk_item(assigns, row_value, idx) %>
          <% @desk_strings? -> %>
            <%= desk_string(assigns, row_value, idx) %>
          <% @desk_refs? -> %>
            <%= desk_ref(assigns, row_value, idx) %>
          <% true -> %>
          <li class={"bp-array-row " <> if(composite_rows?(@field), do: "bp-array-row-item", else: "")} data-row-index={idx} data-row-key={row_key(row_value)}>
            <div class="bp-array-row-body">
              <%= render_element(assigns, row_value, idx) %>
            </div>
            <div class="bp-array-row-actions">
              <%= if @ordered? do %>
                <button
                  type="button"
                  class="bp-array-btn bp-array-btn-up"
                  phx-click={@on_reorder}
                  phx-target={@target}
                  phx-value-action="move_up"
                  phx-value-field={@field.name}
                  phx-value-path={@path}
                  phx-value-index={idx}
                  phx-value-key={row_key(row_value)}
                  disabled={@readonly or idx == 0}
                  aria-label={gettext("Move up")}
                >▲</button>
                <button
                  type="button"
                  class="bp-array-btn bp-array-btn-down"
                  phx-click={@on_reorder}
                  phx-target={@target}
                  phx-value-action="move_down"
                  phx-value-field={@field.name}
                  phx-value-path={@path}
                  phx-value-index={idx}
                  phx-value-key={row_key(row_value)}
                  disabled={@readonly or idx == length(@rows) - 1}
                  aria-label={gettext("Move down")}
                >▼</button>
              <% end %>
              <button
                type="button"
                class="bp-array-btn bp-array-btn-remove"
                phx-click={@on_reorder}
                phx-target={@target}
                phx-value-action="remove_row"
                phx-value-field={@field.name}
                phx-value-path={@path}
                phx-value-index={idx}
                phx-value-key={row_key(row_value)}
                disabled={@readonly}
                aria-label={gettext("Remove row")}
              >×</button>
            </div>
            <%= for err <- row_errors(@errors, idx) do %>
              <span class="error" data-error-for-row={idx}><%= err %></span>
            <% end %>
            <%= for warn <- row_errors(@warnings, idx) do %>
              <span class="warning" role="note" data-warning-for-row={idx}><%= warn %></span>
            <% end %>
          </li>
          <% end %>
        <% end %>
      </ol>
      <ArrayItemDialog.help :if={@desk_rows?} id={help_id(assigns)} />
      <%!-- In the desk the button is named "Add item", the name Sanity's
            Studio gives it (string-arrays J34); the "+" is decoration. An
            object item it adds opens in its dialog (`open`). --%>
      <ArrayItemMenu.add_menu
        :if={@typing}
        id={array_dom_id(assigns) <> "-add"}
        types={@typing.types}
        field={@field.name}
        path={@path}
        count={length(@rows)}
        readonly={@readonly}
        on_reorder={@on_reorder}
        target={@target}
      />
      <button
        :if={!@typing}
        type="button"
        class="bp-array-btn bp-array-btn-add"
        phx-click={@on_reorder}
        phx-target={@target}
        phx-value-action="add_row"
        phx-value-field={@field.name}
        phx-value-path={@path}
        phx-value-open={(@desk_items? or @desk_refs?) && "item"}
        disabled={@readonly}
      ><%= if @id_base do %><span aria-hidden="true">+ </span><%= gettext("Add item") %><% else %>+ <%= gettext("Add") %><% end %></button>
    </fieldset>
    """
  end

  # ─── public helpers — pure list operations the parent LiveView calls when
  # handling a reorder event. They are the single source of truth for the
  # "array up/down persistence" contract (Phase 0 line 60). ───────────────

  @doc "Swap rows `idx` and `idx-1`. Returns the list unchanged if `idx <= 0`."
  @spec move_up(list(), non_neg_integer()) :: list()
  def move_up(list, idx) when is_list(list) and is_integer(idx) and idx > 0 do
    if idx < length(list), do: do_swap(list, idx - 1, idx), else: list
  end

  def move_up(list, _), do: list

  @doc "Swap rows `idx` and `idx+1`. Returns the list unchanged if `idx` is the last row."
  @spec move_down(list(), non_neg_integer()) :: list()
  def move_down(list, idx) when is_list(list) and is_integer(idx) and idx >= 0 do
    if idx < length(list) - 1, do: do_swap(list, idx, idx + 1), else: list
  end

  def move_down(list, _), do: list

  @doc "Append a row to the list."
  @spec add_row(list(), term()) :: list()
  def add_row(list, row) when is_list(list), do: list ++ [row]

  @doc "Remove the row at `idx`. Returns the list unchanged if `idx` is out of range."
  @spec remove_row(list(), non_neg_integer()) :: list()
  def remove_row(list, idx) when is_list(list) and is_integer(idx) and idx >= 0 do
    if idx < length(list), do: List.delete_at(list, idx), else: list
  end

  def remove_row(list, _), do: list

  # ─── private ────────────────────────────────────────────────────────────────

  defp do_swap(list, i, j) do
    a = Enum.at(list, i)
    b = Enum.at(list, j)

    list
    |> List.replace_at(i, b)
    |> List.replace_at(j, a)
  end

  # `BarkparkWeb.Studio.EditorSchema`'s plain member types.
  @plain_row_types ~w(string text number boolean url email date datetime)

  defp render_element(assigns, row_value, idx) do
    item = element_field(assigns.field)
    row_path = "#{assigns.path}[#{idx}]"

    case item.type do
      # Gyldendal parity E1.5 — a composite ROW is Sanity's array item: a
      # collapsed <details> whose summary is the item's PREVIEW (title,
      # subtitle, thumbnail — from the element's `preview` spec or the first
      # string / image subfield), opened only while the row is empty. The
      # composite itself renders `bare` inside; three feature cards read as
      # three one-line rows instead of six thousand pixels of raw inputs.
      "composite" ->
        preview = item_preview(item, row_value, preview_ctx(assigns))

        item_row(%{
          item: item,
          idx: idx,
          preview: preview,
          # A row carrying a finding opens so the author sees it (E1.11).
          open: row_empty?(row_value) or row_findings?(assigns, idx),
          finding: row_findings?(assigns, idx),
          row_id:
            item_row_id(
              assigns,
              item_path(assigns, assigns.path),
              idx,
              row_value,
              Map.get(assigns, :dup_keys, %{})
            ),
          body: composite_row_body(assigns, item, row_value, idx)
        })

      # Gyldendal parity E1.6 (task-cd8e10ca44ccb932 criterion 1) — an image
      # ROW is Sanity's image array item («Fremhevete bilder»): the same
      # bp-media-picker a top-level image field mounts (hotspot / alt opt-ins
      # from the element declaration), inside a collapsed row whose summary
      # shows the thumbnail and the alt text. Before this the row fell through
      # to a bare text input holding the image's JSON.
      "image" ->
        opts = subfield_attr(item, :raw) || %{}
        map = image_row_map(row_value)
        # As a top-level image field: the alt text may be declared as a flag, an
        # option or a field of the image.
        flags = BarkparkWeb.Components.FieldInputs.image_picker_flags(opts)

        item_row(%{
          item: item,
          idx: idx,
          preview: %{
            title: image_row_title(map, item),
            subtitle: nil,
            media: media_url(map, preview_ctx(assigns))
          },
          open: map == %{},
          finding: false,
          row_id:
            item_row_id(
              assigns,
              item_path(assigns, assigns.path),
              idx,
              row_value,
              Map.get(assigns, :dup_keys, %{})
            ),
          body:
            image_row(%{
              wrap_id: ref_row_id(assigns.field, row_path, map, idx),
              input_name: row_path,
              row_value: if(map == %{}, do: "", else: Jason.encode!(map)),
              hotspot: flags.hotspot,
              alt: flags.alt,
              value_shape: BarkparkWeb.Components.FieldInputs.image_value_shape(opts),
              dataset: assigns[:dataset] || "production",
              scope_prefix: assigns[:scope_prefix] || "",
              api_token_raw: assigns[:api_token_raw] || "",
              on_change: assigns.on_change,
              readonly: assigns.readonly
            })
        })

      "arrayOf" ->
        array_field(%{
          field: item,
          value: row_value || [],
          errors: row_subfield_errors(assigns.errors, idx),
          warnings: row_subfield_errors(assigns.warnings, idx),
          on_change: assigns.on_change,
          on_reorder: assigns.on_reorder,
          plugin_name: assigns.plugin_name,
          path: row_path,
          readonly: assigns.readonly,
          read_doc: Map.get(assigns, :read_doc, false),
          switch_doc: assigns[:switch_doc],
          id_segments: row_id_segments(assigns, row_value, idx, Map.get(assigns, :dup_keys, %{})),
          target: Map.get(assigns, :target),
          # What an editor in it is named by (`LanguageRows`).
          root: assigns[:root],
          row_mounts: assigns[:row_mounts] || %{},
          ref_titles: assigns[:ref_titles] || %{}
        })

      "codelist" ->
        CodelistField.codelist_field(%{
          field: item,
          value: row_value,
          errors: row_subfield_errors(assigns.errors, idx),
          on_change: assigns.on_change,
          plugin_name: assigns.plugin_name,
          path: row_path,
          readonly: assigns.readonly
        })

      "localizedText" ->
        # The row's `_key` goes with it, as an object row's does.
        keyed_row_body(%{
          key: row_key(row_value),
          name: "#{row_path}._key",
          at: row_at(assigns, idx),
          drew: row_drew(assigns, idx, row_value),
          body:
            LocalizedTextField.localized_text_field(%{
              field: item,
              value: row_value || %{},
              errors: row_subfield_errors(assigns.errors, idx),
              on_change: assigns.on_change,
              path: row_path,
              row_id: localized_row_id(assigns, row_path, row_value, idx),
              row:
                LanguageRows.row(
                  row_path,
                  nil,
                  assigns[:root],
                  assigns[:row_mounts],
                  assigns[:switch_doc]
                ),
              readonly: assigns.readonly
            })
        })

      "reference" ->
        # Per-row picker (tsk-dossier-ref-picker) — same WC + hidden-input +
        # BarkparkFieldBridge shape as FieldInputs, row-scoped. The wrapper
        # id is keyed on (name, VALUE): phx-update="ignore" pins the WC's
        # internal DOM to the id, so a reorder/selection that changes the
        # row's value changes the id too → LiveView swaps in a fresh wrapper
        # rendering the right value instead of leaving a stale ignored node.
        {ref_filter, ref_filter_params} =
          BarkparkWeb.Components.FieldInputs.reference_filter_attrs(item, assigns[:root], nil)

        reference_row(%{
          ref_filter: ref_filter,
          ref_filter_params: ref_filter_params,
          wrap_id: reference_row_id(assigns.field, row_path, row_value, idx),
          input_name: row_path,
          row_value: BarkparkWeb.Components.FieldInputs.reference_id(row_value),
          row_label: row_label(assigns, idx),
          ref_type: ref_type_of(item),
          dataset: assigns[:dataset] || "production",
          scope_prefix: assigns[:scope_prefix] || "",
          api_token_raw: assigns[:api_token_raw] || "",
          on_change: assigns.on_change,
          readonly: assigns.readonly
        })

      # A stored object or list in a list of plain values
      # (task-7655868c8b346c43): no input can hold it, so it is shown as it is
      # and posted back unchanged (`Forms.coerce_params/2` reads `_json`). The
      # row can still be removed.
      type when (is_map(row_value) or is_list(row_value)) and type in @plain_row_types ->
        kept_row(%{input_name: row_path <> "[_json]", json: Jason.encode!(row_value)})

      _ ->
        leaf_assigns = %{
          input_id: leaf_id(assigns, idx),
          input_name: row_path,
          value: leaf_display(row_value),
          row_label: row_label(assigns, idx),
          on_change: assigns.on_change,
          readonly: assigns.readonly
        }

        if item.type == "text" do
          rows = CompositeField.text_rows(item)
          CompositeField.textarea_input(Map.put(leaf_assigns, :rows, rows))
        else
          leaf_input(leaf_assigns)
        end
    end
  end

  # An object row's fields: the composite drawn `bare`, the row drawing its
  # frame. The old Studio's open-in-place row and the desk's item dialog
  # draw the same fields under the same names. In the desk's dialog an
  # input's id is the item's path and the field's name
  # (`links[_key=="l1"].url`), as Sanity's Studio names it.
  #
  # A row with a `_key` posts it beside its fields, as `ObjectForm` does for a
  # typed member: the save writes each row's fields to the row of that key, so
  # a post sent before another editor took a row out or moved one never lands
  # in the row now at its old index (task-12ff178d188b04b4).
  defp composite_row_body(assigns, item, row_value, idx, id_base \\ nil) do
    keyed_row_body(%{
      key: row_key(row_value),
      name: "#{assigns.path}[#{idx}]._key",
      at: row_at(assigns, idx),
      drew: row_drew(assigns, idx, row_value),
      body: composite_row_fields(assigns, item, row_value, idx, id_base)
    })
  end

  # A keyless row's place count (`RowAt`) and the digest of its value as
  # drawn (`RowDrew`): outside the editor wrappers, so the page's patch
  # keeps them current, and a post says whether the page had redrawn the
  # row A removed (task-a9d2941b9310bf0b) and which row it drew at that
  # index (task-0a49ab89a2f9b949).
  defp keyed_row_body(assigns) do
    assigns = Map.put_new(assigns, :drew, nil)

    ~H"""
    <input :if={@key} type="hidden" name={@name} value={@key} /><input
      :if={!@key and @at}
      type="hidden"
      name="_bp_row_at[]"
      value={@at}
    /><input :if={!@key and @drew} type="hidden" name="_bp_row_drew[]" value={@drew} /><%= @body %>
    """
  end

  defp row_at(%{path: "doc[" <> _ = path} = assigns, idx),
    do: RowAt.value(assigns[:row_mounts] || %{}, "#{path}[#{idx}]")

  defp row_at(_assigns, _idx), do: nil

  defp row_drew(%{path: "doc[" <> _ = path}, idx, row_value),
    do: RowDrew.value("#{path}[#{idx}]", row_value)

  defp row_drew(_assigns, _idx, _row_value), do: nil

  defp composite_row_fields(assigns, item, row_value, idx, id_base) do
    CompositeField.composite_field(%{
      id_base: id_base,
      field: item,
      value: row_value || %{},
      errors: row_subfield_errors(assigns.errors, idx),
      warnings: row_subfield_errors(assigns.warnings, idx),
      on_change: assigns.on_change,
      plugin_name: assigns.plugin_name,
      path: "#{assigns.path}[#{idx}]",
      readonly: assigns.readonly,
      read_doc: Map.get(assigns, :read_doc, false),
      bare: true,
      # Picker context for reference / image subfields inside the row
      # (Gyldendal parity E1.6) — a scoped workspace's picker must
      # search its own scope, not the flat default.
      dataset: assigns[:dataset] || "production",
      scope_prefix: assigns[:scope_prefix] || "",
      api_token_raw: assigns[:api_token_raw] || "",
      root: assigns[:root],
      switch_doc: assigns[:switch_doc],
      id_segments: row_id_segments(assigns, row_value, idx, Map.get(assigns, :dup_keys, %{})),
      row_mounts: assigns[:row_mounts] || %{},
      on_reorder: assigns[:on_reorder] || "array_op",
      target: assigns[:target],
      ref_titles: assigns[:ref_titles] || %{}
    })
  end

  # The desk's object row (`ArrayItemDialog`): its preview, menu and dialog.
  defp desk_item(assigns, row_value, idx) do
    item = element_field(assigns.field)
    dupes = Map.get(assigns, :dup_keys, %{})
    stem = item_stem(assigns.id_base, row_value, idx, dupes)

    ArrayItemDialog.row(%{
      stem: stem,
      row_id: item_row_id(assigns, item_path(assigns, assigns.path), idx, row_value, dupes),
      idx: idx,
      key: row_key(row_value),
      count: length(assigns.rows),
      field: assigns.field.name,
      field_title: assigns.title,
      path: assigns.path,
      preview: item_preview(item, row_value, preview_ctx(assigns)),
      finding: row_findings?(assigns, idx),
      readonly: assigns.readonly,
      read_doc: Map.get(assigns, :read_doc, false),
      types: (assigns[:typing] || %{})[:types],
      on_reorder: assigns.on_reorder,
      target: assigns.target,
      help_id: help_id(assigns),
      body: composite_row_body(assigns, typed_member(item, row_value), row_value, idx, stem),
      errors: row_errors(assigns.errors, idx),
      warnings: row_errors(assigns.warnings, idx)
    })
  end

  # The desk's string row (`ArrayStringRow`): handle, input and menu. A
  # string has no `_key`, so the row is named by its place.
  defp desk_string(assigns, row_value, idx) do
    ArrayStringRow.row(%{
      stem: "#{assigns.id_base}[#{idx}]",
      idx: idx,
      count: length(assigns.rows),
      field: assigns.field.name,
      path: assigns.path,
      readonly: assigns.readonly,
      read_doc: Map.get(assigns, :read_doc, false),
      on_reorder: assigns.on_reorder,
      target: assigns.target,
      help_id: help_id(assigns),
      body: render_element(assigns, row_value, idx),
      errors: row_errors(assigns.errors, idx),
      warnings: row_errors(assigns.warnings, idx)
    })
  end

  # The desk's reference row (`ArrayRefRow`): handle, the target as a link
  # (or its id, when it cannot be read or named), and menu. An empty row is
  # the reference search, the picker's own row.
  defp desk_ref(assigns, row_value, idx) do
    item = element_field(assigns.field)
    dupes = Map.get(assigns, :dup_keys, %{})
    stem = item_stem(assigns.id_base, row_value, idx, dupes)
    value = BarkparkWeb.Components.FieldInputs.reference_id(row_value)
    id = if value != "", do: Barkpark.Content.published_id(value)
    target = id && Map.get(assigns[:ref_targets] || %{}, id)
    link = assigns[:ref_link]

    ArrayRefRow.row(%{
      stem: stem,
      idx: idx,
      key: row_key(row_value),
      count: length(assigns.rows),
      field: assigns.field.name,
      path: assigns.path,
      input_name: "#{assigns.path}[#{idx}]",
      value: value,
      target: target,
      link: ref_open(link, id, target, item_stem(assigns.field.name, row_value, idx, dupes)),
      types: ref_types(item),
      search: if(value == "", do: render_element(assigns, row_value, idx)),
      readonly: assigns.readonly,
      read_doc: Map.get(assigns, :read_doc, false),
      on_reorder: assigns.on_reorder,
      phx_target: assigns.target,
      help_id: help_id(assigns),
      errors: row_errors(assigns.errors, idx),
      warnings: row_errors(assigns.warnings, idx)
    })
  end

  # Where a row's target opens: only a target read and there.
  defp ref_open(link, id, %{type: type}, stem)
       when is_function(link, 3) and is_binary(id) and is_binary(type),
       do: link.(id, type, stem)

  defp ref_open(_link, _id, _target, _stem), do: nil

  defp ref_types(item) do
    case ref_type_of(item) do
      "" -> []
      types -> String.split(types, ",")
    end
  end

  # Several item types in one object member (barkpark-studio decision 0005,
  # `post.links`): `options.typeField` names the select that says which type
  # an item is, `options.fieldsByType` the fields each type has. The desk's
  # dialog shows an item's own type's fields, without the select, as the
  # TanStack Studio does. A field it does not draw is not posted, and the
  # save keeps its stored value (`Content.Forms`: a stored key the form
  # never rendered is kept), so the item's type and any other field stay.
  defp typed_member(item, row) do
    with %{typeField: field, fieldsByType: by} <- member_typing(item),
         kind when is_binary(kind) <- is_map(row) && row[field],
         names when is_list(names) <- by[kind] do
      fields = Map.get(item, :fields) || []

      shown =
        for n <- names, f = Enum.find(fields, &(subfield_attr(&1, :name) == n)), f != nil, do: f

      Map.put(item, :fields, shown)
    else
      _ -> item
    end
  end

  @doc false
  # The member's typing, with the types the select lists, or nil.
  def member_typing(item) do
    raw = subfield_attr(item, :raw) || %{}
    options = if is_map(raw["options"]), do: raw["options"], else: %{}
    field = options["typeField"]
    by = options["fieldsByType"]
    select = Enum.find(Map.get(item, :fields) || [], &(subfield_attr(&1, :name) == field))

    types =
      select
      |> subfield_attr(:options)
      |> Barkpark.Content.SelectOptions.normalize()
      |> Enum.map(&%{value: &1.value, title: &1.label})

    if is_binary(field) and is_map(by) and types != [],
      do: %{typeField: field, fieldsByType: by, types: types}
  end

  # Sanity's path of an item: by its `_key` when it has one of its own, else
  # by its place.
  defp item_stem(base, row, idx, dupes) do
    case unique_row_key(row, dupes) do
      nil -> "#{base}[#{idx}]"
      key -> ~s(#{base}[_key=="#{key}"])
    end
  end

  defp row_key(%{"_key" => key}) when is_binary(key) and key != "", do: key
  defp row_key(_row), do: nil

  defp unique_row_key(row, dupes) do
    case row_key(row) do
      key when is_binary(key) and not is_map_key(dupes, key) -> key
      _ -> nil
    end
  end

  defp row_id_segments(assigns, row, idx, dupes) do
    row_id_segments(Map.get(assigns, :id_segments, []), unique_row_key(row, dupes), idx)
  end

  # An index still identifies a container but cannot identify a pending switch.
  defp row_id_segments(segments, key, idx) do
    case {segments, key} do
      {[], key} when is_binary(key) -> []
      {[_ | _] = base, nil} -> [idx | base]
      {[_ | _] = base, key} -> [[key] | base]
      _ -> nil
    end
  end

  defp help_id(assigns), do: array_dom_id(assigns) <> "-dnd-help"

  defp array_dom_id(assigns) do
    segments = array_id_segments(assigns)

    if DomId.dotted?(segments),
      do: "bp-array-:" <> DomId.encode(DomId.identity(segments)),
      else: "bp-array-" <> sanitize_id("#{assigns.field.name}#{assigns.path}")
  end

  defp array_id_segments(%{id_segments: [_ | _] = segments}), do: segments
  defp array_id_segments(_assigns), do: []

  # The desk draws an object array's rows as items (`ArrayItemDialog`); the
  # old Studio, and an array of anything else, keeps its rows.
  defp desk_items?(%{id_base: base, field: field}) when is_binary(base),
    do: composite_rows?(field)

  defp desk_items?(_assigns), do: false

  # The desk draws an array of strings (or texts) as the TanStack Studio's
  # rows (`ArrayStringRow`), as its `StringArrayInput` does.
  defp desk_strings?(%{id_base: base, field: field}) when is_binary(base),
    do: subfield_attr(element_field(field), :type) in ["string", "text"]

  defp desk_strings?(_assigns), do: false

  # The desk draws an array of references as the TanStack Studio's rows
  # (`ArrayRefRow`), as its `RefArrayInput` does: a link to each target. A
  # list of media references keeps the media picker's row.
  #
  # Only an array handed its targets and how to open them (`ref_link`, the
  # adapter's, for a document's own fields) is drawn so. An array inside an
  # object (`CompositeField`, an item's dialog) is handed neither: its
  # targets are not read, and a row would be a bare id with no search. It
  # keeps the picker's row, as before (#26340 review).
  defp desk_refs?(%{id_base: base, field: field} = assigns) when is_binary(base) do
    item = element_field(field)

    is_function(assigns[:ref_link], 3) and subfield_attr(item, :type) == "reference" and
      ref_type_of(item) != "mediaAsset"
  end

  defp desk_refs?(_assigns), do: false

  # task-7f47b7ad78b08048: whether a row is open is the person's, as Sanity's.
  # `open` is the row's state when it is first drawn (a new or empty row, one
  # with a finding); after that a patch leaves the browser's `open` alone
  # (`JS.ignore_attributes`). It used to be worked out again on every render,
  # so the save after the first keys in a new or opened row closed it, hid the
  # focused field and dropped the next keys. A finding that arrives later
  # still opens the row: `data-row-finding` comes with it, and
  # `bp-array-focus.js` opens a row that gains it. The server only opens.
  defp item_row(assigns) do
    assigns = Map.put_new(assigns, :finding, false)

    ~H"""
    <details
      class="bp-array-item"
      id={@row_id}
      open={@open}
      data-row-index={@idx}
      data-row-finding={@finding}
      phx-mounted={Phoenix.LiveView.JS.ignore_attributes("open")}
    >
      <summary class="bp-array-item-summary">
        <span :if={@preview.media} class="bp-array-item-media" aria-hidden="true">
          <img src={@preview.media} alt="" loading="lazy" />
        </span>
        <span
          :if={!@preview.media and @preview[:icon] != nil}
          class="bp-array-item-media bp-array-item-media-icon"
          aria-hidden="true"
          data-type-icon={@preview[:icon]}
        ><BarkparkWeb.Icons.desk_icon name={@preview[:icon]} size={16} /></span>
        <span :if={!@preview.media and @preview[:icon] == nil} class="bp-array-item-media bp-array-item-media-empty" aria-hidden="true"></span>
        <span class="bp-array-item-text">
          <span class="bp-array-item-title"><%= @preview.title %></span>
          <span :if={@preview.subtitle} class="bp-array-item-subtitle"><%= @preview.subtitle %></span>
        </span>
        <span class="bp-array-item-chevron" aria-hidden="true">▾</span>
      </summary>
      <div class="bp-array-item-body">
        <%= @body %>
      </div>
    </details>
    """
  end

  # The item preview. A schema may declare Sanity's `preview.select`-like spec
  # on the element: `"preview": {"title": "title", "subtitle": "buttonHref",
  # "media": "backgroundImage"}` — each a subfield NAME (dotted paths walk
  # nested maps, `image.url` for a picker value). Without a spec: title is the
  # first non-empty string/text subfield, media the first image subfield's
  # url, subtitle nil. An empty row reads as the element's title ("Feature-
  # kort") so a freshly added card is named before it has content.
  @doc false
  def item_preview(item, row_value, ctx \\ %{}) do
    row = if is_map(row_value), do: row_value, else: %{}
    spec = (subfield_attr(item, :raw) || %{}) |> Map.get("preview") || %{}
    subs = (Map.get(item, :fields) || []) |> Enum.reject(&is_nil/1)
    # A named member of a typed array (`of: [%{"type" => "object", ...}]`)
    # keeps its subfields only in its raw schema; its references are found there.
    ref_subs = if subs == [], do: raw_subs(item), else: subs

    title =
      text(row, ref_subs, spec["title"], ctx) ||
        first_text(row, subs) ||
        title_for(item) ||
        gettext("Item")

    %{
      title: title,
      subtitle: text(row, ref_subs, spec["subtitle"], ctx),
      media: media_url(pick(row, spec["media"]) || first_image(row, subs), ctx),
      # task-835fe5219585ca80: the member type's icon (a named object type
      # carries its schema's), drawn when the row has no media; the document
      # icon when the member has none.
      icon: BarkparkWeb.Icons.row_icon((subfield_attr(item, :raw) || %{})["icon"])
    }
  end

  defp raw_subs(item) do
    case subfield_attr(item, :raw) do
      %{"fields" => fields} when is_list(fields) -> Enum.filter(fields, &is_map/1)
      _ -> []
    end
  end

  # A preview's title or subtitle as words. A reference subfield (a doc
  # link's `target`) reads as its target's title when the desk has it
  # (`ctx.ref_titles`), else as its id; any other value that is not text
  # shows nothing.
  defp text(row, subs, path, ctx) do
    case pick(row, path) do
      nil ->
        nil

      value ->
        if reference_sub?(subs, path),
          do: ref_title(value, Map.get(ctx, :ref_titles) || %{}),
          else: if(is_binary(value), do: value)
    end
  end

  defp reference_sub?(subs, path) when is_binary(path),
    do:
      Enum.any?(
        subs,
        &(subfield_attr(&1, :name) == path and subfield_attr(&1, :type) == "reference")
      )

  defp reference_sub?(_subs, _path), do: false

  defp ref_title(%{"_ref" => id}, titles), do: ref_title(id, titles)

  defp ref_title(id, titles) when is_binary(id),
    do: Map.get(titles, Barkpark.Content.published_id(id)) || id

  defp ref_title(_value, _titles), do: nil

  defp pick(_row, nil), do: nil

  defp pick(row, path) when is_binary(path) do
    row
    |> get_in_path(String.split(path, "."))
    |> case do
      "" -> nil
      v when is_binary(v) -> v
      %{} = m -> m
      _ -> nil
    end
  end

  defp get_in_path(v, []), do: v
  defp get_in_path(%{} = m, [h | t]), do: get_in_path(Map.get(m, h), t)
  defp get_in_path(_, _), do: nil

  defp first_text(row, subs) do
    Enum.find_value(subs, fn sub ->
      type = subfield_attr(sub, :type)
      name = subfield_attr(sub, :name)

      if type in ["string", "text"] and is_binary(name) do
        case Map.get(row, name) do
          v when is_binary(v) and v != "" -> v
          _ -> nil
        end
      end
    end)
  end

  defp first_image(row, subs) do
    Enum.find_value(subs, fn sub ->
      if subfield_attr(sub, :type) == "image", do: Map.get(row, subfield_attr(sub, :name))
    end)
  end

  # Where a Sanity image id is served from: the field's dataset and scope.
  defp preview_ctx(assigns),
    do: %{
      dataset: assigns[:dataset] || "production",
      scope_prefix: assigns[:scope_prefix] || "",
      ref_titles: assigns[:ref_titles] || %{}
    }

  # A picker value is a bare URL or a JSON/map {url, assetId, …}, or the
  # reference shape {asset: {_ref}} (task-7ea6f41cede5ee97).
  defp media_url(%{"url" => url}, _ctx) when is_binary(url) and url != "", do: url

  defp media_url(%{"asset" => %{"_ref" => ref}}, ctx) when is_binary(ref) do
    BarkparkWeb.Components.FieldInputs.sanity_image_url(
      ref,
      Map.get(ctx, :scope_prefix, ""),
      Map.get(ctx, :dataset, "production"),
      120
    )
  end

  defp media_url(v, _ctx) when is_binary(v) do
    cond do
      v == "" ->
        nil

      String.starts_with?(v, "{") ->
        v
        |> Jason.decode()
        |> case do
          {:ok, %{"url" => url}} when is_binary(url) and url != "" -> url
          _ -> nil
        end

      true ->
        v
    end
  end

  defp media_url(_, _ctx), do: nil

  defp row_empty?(nil), do: true

  defp row_empty?(%{} = m),
    do: Enum.all?(m, fn {_, v} -> v in [nil, "", [], %{}] or v == false end)

  defp row_empty?(_), do: false

  defp composite_rows?(field), do: subfield_attr(element_field(field), :type) == "composite"

  # A row's <details> id. Its open state is the browser's (task-7f47b7ad78b08048),
  # kept on the element LiveView matches by id, so the id follows the row's
  # `_key` when it has one: after a move or a remove, the open state stays with
  # the row, not with the position. A row without a key, or whose key another
  # row shares, keeps its index id: two elements never share an id. `path`
  # names each outer row by its key too (`item_path/2`), so an inner item
  # keeps its id when another editor moves the outer rows.
  defp item_row_id(assigns, path, idx, row, dupes) do
    segments = array_id_segments(assigns)
    key = unique_row_key(row, dupes)
    field_name = assigns.field.name

    cond do
      DomId.dotted?(segments) ->
        identity = DomId.identity(row_id_segments(segments, key, idx))
        "bp-item-:" <> DomId.encode(identity)

      key ->
        "bp-item-" <> sanitize_id("#{field_name}#{path}") <> "-k-" <> sanitize_id(key)

      true ->
        "bp-item-" <> sanitize_id("#{field_name}#{path}[#{idx}]")
    end
  end

  # The array's path for its item ids: each outer row by its key
  # (`CompositeField.outer_keyed_path/3`, task-8fcca3149813ccb9).
  defp item_path(assigns, path),
    do: CompositeField.outer_keyed_path(path, assigns[:root], assigns[:row_mounts] || %{})

  # The `_key`s more than one row of `list` carries.
  defp dup_keys(list) when is_list(list) do
    list
    |> Enum.flat_map(fn
      %{"_key" => k} when is_binary(k) -> [k]
      _ -> []
    end)
    |> Enum.frequencies()
    |> Enum.filter(fn {_k, n} -> n > 1 end)
    |> Map.new()
  end

  defp dup_keys(_), do: %{}

  defp sanitize_id(s), do: s |> String.replace(~r/[^A-Za-z0-9_-]+/, "-") |> String.trim("-")

  # mediaAsset references browse/select from the media library; everything
  # else gets the generic document typeahead.
  defp reference_row(%{ref_type: "mediaAsset"} = assigns) do
    ~H"""
    <div id={@wrap_id} phx-update="ignore" phx-hook="BarkparkFieldBridge" class="bp-array-ref-row" data-filter-params={@ref_filter_params}>
      <input
        type="hidden"
        id={"#{@wrap_id}-h"}
        name={@input_name}
        value={@row_value}
        phx-change={@on_change}
      />
      <bp-media-picker data-strings={BarkparkWeb.StudioLocale.component_strings(:media)}
        value={@row_value}
        value-mode="reference"
        dataset={@dataset}
        scope-prefix={@scope_prefix}
        data-bridge-target={"#{@wrap_id}-h"}
        data-token={@api_token_raw}
      ></bp-media-picker>
    </div>
    """
  end

  defp reference_row(assigns) do
    ~H"""
    <div id={@wrap_id} phx-update="ignore" phx-hook="BarkparkFieldBridge" class="bp-array-ref-row">
      <input
        type="hidden"
        id={"#{@wrap_id}-h"}
        name={@input_name}
        value={@row_value}
        phx-change={@on_change}
      />
      <bp-reference-picker data-strings={BarkparkWeb.StudioLocale.component_strings(:reference)}
        value={@row_value}
        ref-type={@ref_type}
        filter={@ref_filter}
        dataset={@dataset}
        scope-prefix={@scope_prefix}
        data-field-label={@row_label}
        data-bridge-target={"#{@wrap_id}-h"}
      ></bp-reference-picker>
    </div>
    """
  end

  # Stable-per-(slot,value) DOM id. phash2 keeps it short + id-safe; idx
  # disambiguates duplicate values across rows.
  defp ref_row_id(field, row_path, row_value, idx) do
    "bp-aref-#{field.name}-#{idx}-#{:erlang.phash2({row_path, row_value})}"
  end

  # A reference row's id hashes the id the picker shows, not the stored
  # shape: a new row holds nil until the form posts its hidden input's "", and
  # a pick may come back as {_ref, _type}. Hashing the raw value changed the
  # id on those saves, LiveView swapped the ignored wrapper, and a search the
  # editor was typing in the new row was lost (task-03b2805eda66cef7).
  defp reference_row_id(field, row_path, row_value, idx),
    do:
      ref_row_id(field, row_path, BarkparkWeb.Components.FieldInputs.reference_id(row_value), idx)

  # refType lives on the RAW field map (a v1 leaf key parse/2 preserves
  # verbatim); parsed %Field{} carries it under .raw, plain maps directly.
  # Several target types (Sanity `to: [...]`) ride comma-joined — the same
  # attribute shape FieldInputs emits (Gyldendal parity E1.6).
  defp ref_type_of(%{raw: %{} = raw}), do: ref_type_of(raw)

  defp ref_type_of(%{} = item) do
    case BarkparkWeb.Components.FieldInputs.reference_types(item) do
      [] -> Map.get(item, :ref_type) || ""
      types -> Enum.join(types, ",")
    end
  end

  # An image row's stored value: the object, its JSON string, or nothing.
  defp image_row_map(%{} = m), do: m

  defp image_row_map(v) when is_binary(v) do
    case String.trim(v) do
      "" ->
        %{}

      t when binary_part(t, 0, 1) == "{" ->
        with({:ok, %{} = m} <- Jason.decode(t), do: m, else: (_ -> %{"url" => v}))

      _ ->
        %{"url" => v}
    end
  end

  defp image_row_map(_), do: %{}

  defp image_row_title(map, item) do
    case Map.get(map, "alt") do
      alt when is_binary(alt) and alt != "" ->
        alt

      _ ->
        case Map.get(map, "url") do
          url when is_binary(url) and url != "" -> url |> String.split("/") |> List.last()
          _ -> title_for(item) || "Image"
        end
    end
  end

  defp image_row(assigns) do
    ~H"""
    <div id={@wrap_id} phx-update="ignore" phx-hook="BarkparkFieldBridge" class="bp-array-image-row">
      <input
        type="hidden"
        id={"#{@wrap_id}-h"}
        name={@input_name}
        value={@row_value}
        phx-change={@on_change}
      />
      <bp-media-picker data-strings={BarkparkWeb.StudioLocale.component_strings(:media)}
        value={@row_value}
        dataset={@dataset}
        scope-prefix={@scope_prefix}
        data-bridge-target={"#{@wrap_id}-h"}
        data-token={@api_token_raw}
        value-shape={@value_shape}
        hotspot={@hotspot}
        alt={@alt}
      ></bp-media-picker>
    </div>
    """
  end

  defp kept_row(assigns) do
    ~H"""
    <input type="hidden" name={@input_name} value={@json} />
    <pre class="bp-input" data-structured-value style="margin:0;white-space:pre-wrap;word-break:break-word;opacity:0.75;"><%= @json %></pre>
    """
  end

  defp leaf_input(assigns) do
    ~H"""
    <input
      type="text"
      class="bp-input"
      id={@input_id}
      name={@input_name}
      value={@value}
      aria-label={@row_label}
      phx-change={@on_change}
      disabled={@readonly}
    />
    """
  end

  # In the desk (an `id_base`) a row's input is named by the array's path and
  # its index, `highlights[3]` as Sanity's Studio names it; elsewhere the old id.
  defp leaf_id(%{id_base: base}, idx) when is_binary(base), do: "#{base}[#{idx}]"

  # A list inside an object or a row: by its path, each row in it by its key.
  # By the field's name alone every row of the outer list shared the ids, and
  # the page matched one row's input with another's (task-3ac37cde7539502e).
  defp leaf_id(%{path: "doc[" <> _ = path} = assigns, idx) do
    if String.match?(path, ~r/^doc\[[^\[\]]*\]$/),
      do: "f-#{assigns.field.name}-#{idx}",
      else: "f-#{sanitize_id(item_path(assigns, path))}-#{idx}"
  end

  defp leaf_id(assigns, idx), do: "f-#{assigns.field.name}-#{idx}"

  # A localizedText row's id stem: the field's name alone is the same in
  # every row (`f-locs[item]-nob` twice), so the row's path tells them apart.
  defp localized_row_id(%{id_base: base} = assigns, _row_path, row, idx) when is_binary(base),
    do: item_stem(base, row, idx, Map.get(assigns, :dup_keys, %{}))

  defp localized_row_id(assigns, row_path, _row, _idx),
    do: "f-" <> sanitize_id(item_path(assigns, row_path))

  # A row's own name: the fieldset legend names the group, not each input,
  # so a screen reader heard only "edit text" per row.
  defp row_label(assigns, idx),
    do: gettext("%{field} %{n}", field: assigns.title, n: idx + 1)

  # Never let a structured row value crash the render: a map/list reaching the
  # leaf fallback (e.g. a block missing its `of` descriptor) has no
  # String.Chars impl — `to_string/1` here used to take down the whole
  # LiveView. Render it as JSON so the row stays visible and editable-adjacent
  # instead of fatal.
  defp leaf_display(nil), do: ""
  defp leaf_display(v) when is_binary(v), do: v
  defp leaf_display(v) when is_number(v) or is_boolean(v) or is_atom(v), do: to_string(v)
  defp leaf_display(v), do: Jason.encode!(v)

  defp typed_rows(assigns, types, value, path, id_path) when is_list(value) do
    dupes = dup_keys(value)
    ctx = preview_ctx(assigns)

    value
    |> Enum.with_index()
    |> Enum.map(fn {row, idx} ->
      row_map = if is_map(row), do: row, else: %{}
      type = row_map["_type"]
      member = Map.get(types, type) || %{type: type, name: type || "item", title: nil}
      preview = item_preview(member, row_map, ctx)
      row_path = "#{path}[#{idx}]"

      %{
        idx: idx,
        type: type,
        key: row_map["_key"],
        member: member,
        value: row_map,
        path: row_path,
        preview: %{preview | title: typed_title(member, row_map, preview.title)},
        row_id: item_row_id(assigns, id_path, idx, row_map, dupes),
        id_segments: row_id_segments(assigns, row_map, idx, dupes),
        fresh?: fresh_row?(member, row_map)
      }
    end)
  end

  defp typed_rows(_assigns, _types, _value, _path, _id_path), do: []

  # A just-added item holds only `_type`, `_key` and its start (declared
  # defaults, the member's `initialValue`; a `"$today"` there is now a date):
  # it opens, so the editor can fill it in at once.
  @doc false
  def fresh_row?(member, row) do
    start = Barkpark.Content.Forms.member_start(subfield_attr(member, :raw) || %{})

    Enum.all?(row, fn {k, v} ->
      k in ["_type", "_key"] or Map.get(start, k) == v or v in [nil, "", [], %{}] or
        v in today_anywhere(Map.get(start, k))
    end)
  end

  # What a `"$today"` start reads somewhere on Earth right now (UTC-12 to
  # UTC+14): a date entered by hand, or one stored days ago, is not fresh.
  defp today_anywhere(start) do
    if Barkpark.Content.Today.token?(start) do
      now = DateTime.utc_now()

      for hours <- [-12, 0, 14],
          do:
            Barkpark.Content.Today.resolve(start, %{
              now: DateTime.add(now, hours * 3600),
              zone: "Etc/UTC"
            })
    else
      []
    end
  end

  # The members "Add item" offers, in declaration order, named by their title.
  defp member_choices(field, types) do
    order =
      case subfield_attr(field, :raw) do
        %{"of" => list} when is_list(list) ->
          for %{} = m <- list, n = m["name"] || m["type"], is_binary(n), do: n

        _ ->
          Map.keys(types)
      end

    for name <- Enum.uniq(order), member = Map.get(types, name), member != nil do
      %{name: name, title: title_for(member) |> blank_to(name)}
    end
  end

  defp blank_to("", fallback), do: fallback
  defp blank_to(nil, fallback), do: fallback
  defp blank_to(v, _fallback), do: v

  # The row's own text names it, then which member it is: "Nye bøker (Produktkort)".
  defp typed_title(member, row, fallback) do
    label = title_for(member)

    text =
      if is_map(row) do
        Enum.find_value(~w(title heading name label internalTitle text), fn k ->
          case row[k] do
            v when is_binary(v) and v != "" -> v
            _ -> nil
          end
        end)
      end

    cond do
      is_binary(text) and label not in [nil, ""] -> "#{text} (#{label})"
      is_binary(text) -> text
      label not in [nil, ""] -> label
      true -> fallback
    end
  end

  # The arrayOf parser stores the element shape on `field.of` (a `%Field{}`).
  defp element_field(%{of: %{} = of}), do: of
  defp element_field(_), do: %{type: "string", name: "item", title: nil}

  # Checklist progress badge (lvw-t6): when the element composite declares a
  # boolean subfield named `met` — the task schema's `acceptance_criteria`
  # shape, and any other checkable-rows arrayOf — the legend shows an
  # "m/n met" badge. Counting semantics are owned by the ONE canonical impl
  # (`Barkpark.Tasks.Criteria.of_list/1`, wire §4): `met` must be exactly
  # `true`, garbage rows count as unmet, and an empty/absent list yields
  # `nil` → no badge (omit, never "0/0"). Read-only render metadata — no
  # events, no persistence.
  defp checklist_progress(field, value) do
    if checklist_field?(element_field(field)) do
      Barkpark.Tasks.Criteria.of_list(value)
    else
      nil
    end
  end

  defp checklist_field?(%{} = item) do
    subfields =
      case subfield_attr(item, :fields) do
        fields when is_list(fields) -> fields
        _ -> []
      end

    subfield_attr(item, :type) == "composite" and
      Enum.any?(subfields, fn f ->
        is_map(f) and subfield_attr(f, :name) == "met" and subfield_attr(f, :type) == "boolean"
      end)
  end

  defp checklist_field?(_), do: false

  # Subfields arrive as parsed `%Field{}` structs (atom keys) or raw schema
  # maps (string keys) depending on the caller — read both.
  defp subfield_attr(%{} = f, key), do: Map.get(f, key) || Map.get(f, Atom.to_string(key))
  defp subfield_attr(_, _), do: nil

  defp title_for(%{title: t}) when is_binary(t) and t != "", do: t

  # The schema parser names an array's item "<array>[item]" (an internal key).
  # Shown as-is it read "Choices[item]" on an empty row; an untitled item is
  # just an "Item" to an editor (task-3630409f12d4a43b).
  defp title_for(%{name: n}) when is_binary(n) do
    if String.ends_with?(n, "[item]"), do: gettext("Item"), else: humanize(n)
  end

  defp title_for(_), do: ""

  defp humanize(name) do
    name
    |> String.replace(~r/[_\-]+/, " ")
    |> String.split(" ", trim: true)
    |> Enum.map_join(" ", &String.capitalize/1)
  end

  defp row_errors(errors, idx) when is_map(errors) do
    case Map.get(errors, idx) do
      list when is_list(list) -> list
      %{__self__: list} when is_list(list) -> list
      _ -> []
    end
  end

  defp row_errors(_, _), do: []

  defp row_subfield_errors(errors, idx) when is_map(errors) do
    case Map.get(errors, idx) do
      sub when is_map(sub) -> sub
      _ -> %{}
    end
  end

  defp row_subfield_errors(_, _), do: %{}

  defp row_findings?(assigns, idx) do
    row_subfield_errors(assigns.errors, idx) != %{} or
      row_subfield_errors(assigns.warnings, idx) != %{}
  end
end
