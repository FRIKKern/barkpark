defmodule BarkparkWeb.Components.Fields.CompositeField do
  @moduledoc """
  HEEx form component for v2 `composite` field type
  (masterplan-20260425-085425, Phase 0 line 55).

  Renders a labeled fieldset with one input per sub-field. Recurses into
  nested `composite`, `arrayOf`, `codelist`, and `localizedText` children.

  ## Assigns

    * `:field` (required) — `%Barkpark.Content.SchemaDefinition.Field{type: "composite"}`
    * `:value` — map keyed by sub-field name (defaults to `%{}`)
    * `:errors` — map of `%{sub_field_name => [error_message, ...]}`; defaults to `%{}`
    * `:on_change` — `phx-change` event name dispatched to parent LiveView
    * `:plugin_name` — codelist plugin scope (optional, defaults to `"core"`)
    * `:path` — dotted path prefix for nested fields (optional)
    * `:readonly` — render values as disabled inputs (defaults to `false`).
      Passes recursively into nested composite / arrayOf / codelist /
      localizedText children. For the v1 leaf fall-through the input
      carries `disabled` so the value remains visible but non-editable.
  """

  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  alias Barkpark.Content.WriteScope
  alias BarkparkWeb.Components.Fields.{ArrayField, CodelistField, LocalizedTextField, Visibility}
  alias BarkparkWeb.Components.Fields.DomId
  alias BarkparkWeb.Studio.Desk.Fieldsets
  alias BarkparkWeb.Studio.StudioLive.Handlers.LanguageRows
  alias BarkparkWeb.Studio.StudioLive.Handlers.RichTextRemote.FormPath
  alias BarkparkWeb.Studio.StudioLive.Handlers.RichTextRemote.RowDraws
  alias BarkparkWeb.Studio.StudioLive.Handlers.RowMounts
  alias BarkparkWeb.Studio.StudioLive.Handlers.TextConfirmed
  alias BarkparkWeb.Studio.StudioLive.Path, as: FieldPath

  attr :field, :map, required: true
  attr :value, :map, default: %{}
  attr :errors, :map, default: %{}
  # Gyldendal parity E1.11 — the warning half of `Validation.check_tree/3`,
  # the same subtree shape as `:errors`, rendered under the subfield it names.
  attr :warnings, :map, default: %{}
  attr :on_change, :string, default: nil
  attr :switch_doc, :string, default: nil
  attr :id_segments, :list, default: []
  attr :plugin_name, :string, default: "core"
  attr :path, :string, default: ""
  attr :readonly, :boolean, default: false
  # Gyldendal parity E1.5 — `bare: true` renders ONLY the body (tabs + sub-
  # fields), no fieldset/details frame of its own. `ArrayField` uses it for a
  # composite ROW, whose collapsible frame + preview summary the array draws.
  attr :bare, :boolean, default: false
  # Picker context for reference / image subfields (Gyldendal parity E1.6).
  attr :dataset, :string, default: "production"
  attr :scope_prefix, :string, default: ""
  attr :api_token_raw, :string, default: ""
  # The document root a `visibleWhen` with the default "document" scope reads;
  # nil reads this object's own value, as before (task-9905a69475b1ff3b).
  attr :root, :map, default: nil
  # `RowMounts`: the counts a row rich text editor's wrapper id carries.
  attr :row_mounts, :map, default: %{}
  # The `phx-click` event and target of the buttons of an `arrayOf` inside
  # this object. The document form keeps "array_op"; the Portable Text block
  # dialog routes them to its own buffer (task-19392d1e6fc661e6).
  attr :on_reorder, :string, default: "array_op"
  attr :target, :any, default: nil
  # A read-only document's object (#26963): its arrays' item menus offer Copy only.
  attr :read_doc, :boolean, default: false
  # This object's bare field path (`cta`), in the desk only: a subfield's
  # input is then `id="cta.kind"`, as Sanity's Studio names it. nil keeps
  # the `f-…` ids.
  attr :id_base, :string, default: nil
  # The desk's titles of reference targets, by id (`Desk.ItemRefs`), for the
  # item previews of an array inside this object.
  attr :ref_titles, :map, default: %{}

  def composite_field(assigns) do
    path = Map.get(assigns, :path, "")

    assigns =
      assigns
      |> Map.put_new(:value, %{})
      |> Map.put_new(:errors, %{})
      |> Map.put_new(:warnings, %{})
      |> Map.put_new(:on_change, nil)
      |> Map.put_new(:switch_doc, nil)
      |> Map.put_new(:id_segments, [])
      |> Map.put_new(:plugin_name, "core")
      |> Map.put_new(:path, "")
      |> Map.put_new(:readonly, false)
      |> Map.put_new(:read_doc, false)
      |> Map.put_new(:bare, false)
      |> Map.put_new(:dataset, "production")
      |> Map.put_new(:scope_prefix, "")
      |> Map.put_new(:api_token_raw, "")
      |> Map.put_new(:root, nil)
      |> Map.put_new(:on_reorder, "array_op")
      |> Map.put_new(:target, nil)
      |> Map.put_new(:id_base, nil)
      |> Map.put_new(:ref_titles, %{})
      |> Map.put(:title, title_for(assigns.field))
      |> Map.put(:description, description_for(assigns.field))
      |> Map.put(:subfields, assigns.field.fields || [])
      |> Map.put(:depth, path_depth(path))
      |> Map.put(:groups, groups_for(assigns.field))
      |> then(&Map.put(&1, :tabs_id, tabs_id(&1)))
      |> put_fold()

    ~H"""
    <%= cond do %>
      <% @bare -> %>
        <.composite_body
          field={@field} value={@value} errors={@errors} warnings={@warnings} subfields={@subfields} groups={@groups}
          tabs_id={@tabs_id} path={@path} readonly={@readonly} on_change={@on_change} plugin_name={@plugin_name}
            dataset={@dataset} scope_prefix={@scope_prefix} api_token_raw={@api_token_raw} root={@root} row_mounts={@row_mounts}
            on_reorder={@on_reorder} target={@target} id_base={@id_base} switch_doc={@switch_doc} read_doc={@read_doc}
            id_segments={@id_segments} ref_titles={@ref_titles}
        />
      <% @depth >= 2 -> %>
        <details class="bp-field bp-field-composite" data-field-type="composite" data-field-name={@field.name} data-level={@depth} open>
          <summary class="bp-field-title"><%= @title %></summary>
          <p :if={@description} class="bp-field-description"><%= @description %></p>
          <.composite_body
            field={@field} value={@value} errors={@errors} warnings={@warnings} subfields={@subfields} groups={@groups}
            tabs_id={@tabs_id} path={@path} readonly={@readonly} on_change={@on_change} plugin_name={@plugin_name}
            dataset={@dataset} scope_prefix={@scope_prefix} api_token_raw={@api_token_raw} root={@root} row_mounts={@row_mounts}
            on_reorder={@on_reorder} target={@target} id_base={@id_base} switch_doc={@switch_doc} read_doc={@read_doc}
            id_segments={@id_segments} ref_titles={@ref_titles}
          />
        </details>
      <% true -> %>
        <fieldset class="bp-field bp-field-composite" data-field-type="composite" data-field-name={@field.name} data-level={@depth} id={@fold_id} data-collapsible={@folds}>
          <legend class="bp-field-title"><%= if @folds do %><Fieldsets.toggle id={@fold_id <> "-toggle"} open={@open} title={@title} /><% else %><%= @title %><% end %></legend>
          <p :if={@description} class="bp-field-description"><%= @description %></p>
          <.composite_body
            field={@field} value={@value} errors={@errors} warnings={@warnings} subfields={@subfields} groups={@groups}
            tabs_id={@tabs_id} path={@path} readonly={@readonly} on_change={@on_change} plugin_name={@plugin_name}
            dataset={@dataset} scope_prefix={@scope_prefix} api_token_raw={@api_token_raw} root={@root} row_mounts={@row_mounts}
            on_reorder={@on_reorder} target={@target} id_base={@id_base} switch_doc={@switch_doc} read_doc={@read_doc}
            id_segments={@id_segments} ref_titles={@ref_titles}
          />
        </fieldset>
    <% end %>
    """
  end

  # In the desk (`id_base` set) an object with `options.collapsible` or
  # `options.collapsed` folds, as the TanStack Studio's and Sanity's: its
  # title is a button. Every subfield stays in the page and posts, folded or
  # open (`Desk.Fieldsets`).
  defp put_fold(%{id_base: base, field: field} = assigns) when is_binary(base) do
    options = Fieldsets.options(field)

    folds = Fieldsets.folds?(options)

    assigns
    |> Map.put(:folds, folds)
    |> Map.put(:open, Fieldsets.open?(options))
    |> Map.put(:fold_id, if(folds, do: Fieldsets.fold_id("bp-fold", base)))
  end

  defp put_fold(assigns),
    do: assigns |> Map.put(:folds, false) |> Map.put(:open, true) |> Map.put(:fold_id, nil)

  # The subfields, optionally under Sanity-style OBJECT GROUPS (Gyldendal
  # parity E1.5). A composite declaring `"groups": [{"name","title","default"?}]`
  # renders a tab strip; each subfield with a `"group"` sits under its tab, a
  # subfield without one is shown on every tab. The active tab is CLIENT
  # state (the `BarkparkFieldGroups` hook toggles `hidden` and re-applies it
  # after every LiveView patch), so switching tabs costs no round trip and an
  # autosave never snaps the author back to the first tab. Every subfield
  # stays in the DOM, so the form serialises the whole object regardless of
  # which tab is showing.
  attr :field, :map, required: true
  attr :value, :map, required: true
  attr :errors, :map, required: true
  attr :warnings, :map, default: %{}
  attr :subfields, :list, required: true
  attr :groups, :list, required: true
  attr :tabs_id, :string, required: true
  attr :path, :string, required: true
  attr :readonly, :boolean, required: true
  attr :on_change, :string, default: nil
  attr :switch_doc, :string, default: nil
  attr :id_segments, :list, default: []
  attr :plugin_name, :string, default: "core"
  attr :dataset, :string, default: "production"
  attr :scope_prefix, :string, default: ""
  attr :api_token_raw, :string, default: ""
  # The document root a `visibleWhen` with the default "document" scope reads;
  # nil reads this object's own value, as before (task-9905a69475b1ff3b).
  attr :root, :map, default: nil
  # `RowMounts`: the counts a row rich text editor's wrapper id carries.
  attr :row_mounts, :map, default: %{}
  attr :on_reorder, :string, default: "array_op"
  attr :target, :any, default: nil
  attr :id_base, :string, default: nil
  attr :read_doc, :boolean, default: false
  attr :ref_titles, :map, default: %{}

  defp composite_body(assigns) do
    ~H"""
    <div
      class="bp-field-body"
      id={if @groups != [], do: @tabs_id, else: nil}
      phx-hook={if @groups != [], do: "BarkparkFieldGroups", else: nil}
      data-default-group={default_group(@groups)}
    >
      <div :if={@groups != []} class="bp-obj-tabs" role="tablist">
        <button
          :for={g <- @groups}
          type="button"
          class="bp-obj-tab"
          role="tab"
          data-group={g["name"]}
          aria-selected={to_string(g["name"] == default_group(@groups))}
          tabindex={if g["name"] == default_group(@groups), do: "0", else: "-1"}
        ><%= g["title"] || g["name"] %></button>
      </div>
      <%= for sub <- @subfields, Visibility.visible?(sub, @root || @value, @value) do %>
        <div class="bp-subfield" data-subfield-name={sub.name} data-group={subfield_group(sub)}>
          <label class="bp-field-label" for={label_for(assigns, sub)}>
            <%= title_for(sub) %>
          </label>
          <p :if={description_for(sub)} class="bp-field-description"><%= description_for(sub) %></p>
          <%= if onix_el = onix_element(sub) do %>
            <span class="bp-onix-hint" data-onix-element>
              ONIX: <code><%= onix_el %></code>
            </span>
          <% end %>
          <%= render_subfield_guarded(assigns, sub) %>
          <%= for err <- own_findings(@errors, sub.name) do %>
            <span class="error" data-error-for={sub.name}><%= err %></span>
          <% end %>
          <%= for warn <- own_findings(@warnings, sub.name) do %>
            <span class="warning" role="note" data-warning-for={sub.name}><%= warn %></span>
          <% end %>
        </div>
      <% end %>
    </div>
    """
  end

  # A SCALAR subfield handed a STRUCTURED stored value — a `{"_ref": …}` in a
  # reference subfield with no target type, a Sanity slug object in a string
  # subfield, a list in a select — reached `to_string/1` in the leaf input and
  # crashed the WHOLE document route (Run-4 save-path matrix, cell
  # `composite.ref`). Render it read-only with NO input, the same idiom
  # `FieldInputs.input/1` uses at the top level; the save then never posts the
  # subfield and `Forms` keeps the stored value byte-identical.
  @structured_ok_subfield_types ~w(composite arrayOf codelist localizedText image)

  # A richText subfield that holds Portable Text, such as the body of a
  # page-builder item or of a custom block in the block dialog, opens in the
  # same Classic rich-text editor as a top-level body (task-eba86f7ba252cb20).
  # The editor edits HTML; `Content.Forms` turns the post back into blocks
  # against the stored ones, so an untouched block keeps its stored bytes.
  # An EMPTY one opens in it too (task-7f47b7ad78b08048): it used to draw a
  # text input until its first save and the editor after, so that save swapped
  # the element under the caret, the focus fell to the page and the next keys
  # were lost ("Note text" in a new array row kept "N").
  defp render_subfield_guarded(%{readonly: false} = assigns, %{type: "richText"} = sub) do
    value = get_value(assigns.value, sub.name, nil)

    if (Barkpark.Content.PortableText.value?(value) or value in [nil, "", []]) and
         Barkpark.Content.RichTextFormat.format(Map.get(sub, :raw) || %{}) != :portable_doc do
      owner_key = get_value(assigns.value, "_key", nil)
      input_id = rt_editor_id(assigns, sub.name, owner_key)
      outer = outer_keys(assigns, sub.name)
      html = drawn_html(value)

      rich_text_subfield_input(%{
        input_name: child_path(assigns.path, sub.name),
        input_id: input_id,
        # Keyed by the item's `_key` too: another row or another document
        # remounts the ignored editor instead of keeping the old text, and a
        # keyed row's editor goes with the row when it moves (`rt_input_id/3`).
        # And by how many times another row came under this one's place
        # (`RowMounts`): a keyless row has no `_key`, and after A removed the
        # row above, the editor kept that row's text and owner entry.
        wrap_id:
          "bp-rt-sub-#{input_id}-#{:erlang.phash2(if(outer == nil, do: owner_key, else: {outer, owner_key}))}" <>
            mount_suffix(assigns),
        owner: owner_entry(child_path(assigns.path, sub.name), owner_key, html, outer),
        # Escaped once: it is written in two attributes.
        html: Phoenix.HTML.html_escape(html),
        label: title_for(sub),
        vocabulary:
          case Barkpark.Content.PortableText.editor_vocabulary(Map.get(sub, :raw) || %{},
                 dialogs: false
               ) do
            nil -> nil
            v -> Jason.encode!(v)
          end
      })
    else
      render_subfield(assigns, sub)
    end
  end

  defp render_subfield_guarded(assigns, %{type: t} = sub)
       when t not in @structured_ok_subfield_types do
    case get_value(assigns.value, sub.name, nil) do
      v when (is_map(v) and not (t == "reference" and is_map_key(v, "_ref"))) or is_list(v) ->
        structured_readonly(%{name: sub.name, json: Jason.encode!(v, pretty: true)})

      _ ->
        render_subfield(assigns, sub)
    end
  end

  defp render_subfield_guarded(assigns, sub), do: render_subfield(assigns, sub)

  @doc """
  The HTML an object rich text's editor draws for `value`, and its digest:
  the owner entry carries the digest, so a post says which draw it was typed
  on even when the owner `_key` comes back to an earlier one
  (task-c0a696a3a5a3900d; `RichTextRemote.UnderLock` records the same).
  The digest is `TextConfirmed.digest/1`'s 64 bits of sha256. It was a
  27-bit `:erlang.phash2/1`: two row draws that shared one were kept as one,
  and a post typed on the first read as typed on the other
  (task-9b705d11bf85560e).
  """
  def drawn_html(value) when value in [nil, "", []], do: ""

  def drawn_html(value) do
    case WriteScope.request_memo([], :drawn_rich_text, fn -> nil end) do
      {^value, html} -> html
      _ -> Barkpark.Content.PortableText.to_html(value)
    end
  end

  @doc """
  Draws `value` and keeps its HTML for the render of the same callback. A save
  has drawn almost all of a text it changed (`PortableText.ParseMemo`), and the
  render after it drew the text from the start: 50k inline objects, twice
  (task-e3b226e2f1f90700). One text is kept, and only until the next callback.
  """
  def keep_drawn(value),
    do: WriteScope.keep_for_request(:drawn_rich_text, {value, drawn_html(value)})

  def drawn_digest(value), do: TextConfirmed.digest(drawn_html(value))

  # The `bp-rich-text-editor` a top-level richText uses, bridged to a hidden
  # input by `BarkparkFieldBridge`. It has no block dialog of its own, so a
  # custom block inside this value shows as its box and is saved unchanged.
  # Its toolbar offers the subfield's declared styles, lists and decorators;
  # with no dialog host it adds no annotation or inline object, and keeps the
  # stored ones.
  defp rich_text_subfield_input(assigns) do
    ~H"""
    <div id={@wrap_id} phx-update="ignore" phx-hook="BarkparkFieldBridge" data-pt-subfield={@input_name}>
      <input type="hidden" id={"bp-rt-hidden-#{@input_id}"} name={@input_name} value={@html} phx-debounce="500" />
      <%!-- The owner `_key` this editor was drawn under and the digest of
           the HTML drawn, inside the ignored wrapper: they change only when a
           remount reaches the page, so a post says which value it was typed
           on (task-c29534c0655f0489), even after a key comes back
           (task-c0a696a3a5a3900d). Outside `doc[...]`, never written. --%>
      <input :if={String.starts_with?(@input_name, "doc[")} type="hidden" name="_bp_rt_owner[]" value={@owner} />
      <bp-rich-text-editor value={@html} data-bridge-target={"bp-rt-hidden-#{@input_id}"}
        data-strings={BarkparkWeb.StudioLocale.component_strings(:rich_text)} data-label={@label}
        data-vocabulary={@vocabulary}
      ></bp-rich-text-editor>
    </div>
    """
  end

  defp structured_readonly(assigns) do
    ~H"""
    <div data-readonly-field={@name} data-structured-value>
      <pre class="bp-input" style="margin:0;white-space:pre-wrap;word-break:break-word;opacity:0.75;"><%= @json %></pre>
      <span style="display:block;margin-top:4px;font-size:11px;opacity:0.55;"><%= gettext("read-only — stored as structured data this field's editor cannot show; saved unchanged") %></span>
    </div>
    """
  end

  # Render dispatch for one sub-field of a composite.
  defp render_subfield(assigns, %{type: "composite"} = sub) do
    sub_assigns = %{
      field: sub,
      value: get_value(assigns.value, sub.name, %{}),
      errors: nested_errors(assigns.errors, sub.name),
      warnings: nested_errors(assigns.warnings, sub.name),
      on_change: assigns.on_change,
      plugin_name: assigns.plugin_name,
      path: child_path(assigns.path, sub.name),
      readonly: assigns.readonly,
      read_doc: Map.get(assigns, :read_doc, false),
      dataset: Map.get(assigns, :dataset) || "production",
      scope_prefix: Map.get(assigns, :scope_prefix) || "",
      api_token_raw: Map.get(assigns, :api_token_raw) || "",
      root: Map.get(assigns, :root),
      row_mounts: Map.get(assigns, :row_mounts) || %{},
      on_reorder: Map.get(assigns, :on_reorder) || "array_op",
      target: Map.get(assigns, :target),
      id_base: child_id_base(assigns, sub.name),
      switch_doc: assigns[:switch_doc],
      id_segments: child_id_segments(assigns.id_segments, sub.name),
      ref_titles: Map.get(assigns, :ref_titles) || %{}
    }

    composite_field(sub_assigns)
  end

  defp render_subfield(assigns, %{type: "arrayOf"} = sub) do
    sub_assigns = %{
      field: sub,
      value: get_value(assigns.value, sub.name, []),
      errors: nested_errors(assigns.errors, sub.name),
      warnings: nested_errors(assigns.warnings, sub.name),
      on_change: assigns.on_change,
      plugin_name: assigns.plugin_name,
      path: child_path(assigns.path, sub.name),
      readonly: assigns.readonly,
      read_doc: Map.get(assigns, :read_doc, false),
      dataset: Map.get(assigns, :dataset) || "production",
      scope_prefix: Map.get(assigns, :scope_prefix) || "",
      api_token_raw: Map.get(assigns, :api_token_raw) || "",
      root: Map.get(assigns, :root),
      row_mounts: Map.get(assigns, :row_mounts) || %{},
      on_reorder: Map.get(assigns, :on_reorder) || "array_op",
      target: Map.get(assigns, :target),
      id_base: child_id_base(assigns, sub.name),
      switch_doc: assigns[:switch_doc],
      id_segments: child_id_segments(assigns.id_segments, sub.name),
      ref_titles: Map.get(assigns, :ref_titles) || %{}
    }

    ArrayField.array_field(sub_assigns)
  end

  defp render_subfield(assigns, %{type: "codelist"} = sub) do
    path = child_path(assigns.path, sub.name)
    value = get_value(assigns.value, sub.name, nil)
    kept = kept_code?(path, value)

    sub_assigns = %{
      field: sub,
      # A stored number is drawn as its text (`CodelistField`).
      value: if(kept and not is_number(value), do: nil, else: value),
      kept: kept,
      errors: nested_errors(assigns.errors, sub.name),
      on_change: assigns.on_change,
      plugin_name: assigns.plugin_name,
      path: path,
      readonly: assigns.readonly,
      id_base: child_id_base(assigns, sub.name)
    }

    CodelistField.codelist_field(sub_assigns)
  end

  defp render_subfield(assigns, %{type: "localizedText"} = sub) do
    sub_assigns = %{
      field: sub,
      value: get_value(assigns.value, sub.name, %{}),
      errors: nested_errors(assigns.errors, sub.name),
      on_change: assigns.on_change,
      path: child_path(assigns.path, sub.name),
      readonly: assigns.readonly,
      id_base: child_id_base(assigns, sub.name),
      # A language's input is this row's own, and its editor goes with the row
      # (`LanguageRows`): named by the field alone, every row shared them.
      row_id: language_row_id(assigns, sub.name),
      row:
        LanguageRows.row(
          assigns.path,
          sub.name,
          Map.get(assigns, :root),
          Map.get(assigns, :row_mounts),
          assigns[:switch_doc]
        )
    }

    LocalizedTextField.localized_text_field(sub_assigns)
  end

  # v1 enum: `select` with inline `options:` list (book.json `bp_export_status.state`).
  defp render_subfield(assigns, %{type: "select"} = sub) do
    leaf_assigns = %{
      field: sub,
      value: get_value(assigns.value, sub.name, ""),
      input_name: child_path(assigns.path, sub.name),
      input_id: row_leaf_id(assigns, sub.name),
      on_change: assigns.on_change,
      readonly: assigns.readonly,
      options: select_options(sub)
    }

    # Gyldendal parity E1.5 — `"layout": "radio"` renders Sanity's radio list.
    if Barkpark.Content.SelectOptions.radio?(sub),
      do: radio_input(leaf_assigns),
      else: select_input(leaf_assigns)
  end

  # Multiline `text` — distinct from single-line `string`. Renders <textarea>.
  defp render_subfield(assigns, %{type: "text"} = sub) do
    leaf_assigns = %{
      field: sub,
      value: get_value(assigns.value, sub.name, ""),
      input_name: child_path(assigns.path, sub.name),
      input_id: row_leaf_id(assigns, sub.name),
      on_change: assigns.on_change,
      readonly: assigns.readonly,
      rows: text_rows(sub)
    }

    textarea_input(leaf_assigns)
  end

  # Gyldendal parity E1 — an `image` SUBFIELD inside a composite renders the
  # same picker a top-level image field does (hotspot / alt opt-ins included),
  # bridged into the composite's own input name. Before this it fell through
  # to a bare text input, so the twin's `cover` composite showed eight raw
  # boxes where Sanity shows one image with a hotspot.
  defp render_subfield(assigns, %{type: "image"} = sub) do
    raw = get_value(assigns.value, sub.name, "")
    value = if is_map(raw), do: Jason.encode!(raw), else: to_string(raw || "")
    opts = Map.get(sub, :raw) || %{}

    leaf_assigns = %{
      input_name: child_path(assigns.path, sub.name),
      input_id: row_leaf_id(assigns, sub.name),
      value: value,
      # The same picker options as a top-level image field, so an `alt`
      # declared as a subfield shows its box here too.
      hotspot: BarkparkWeb.Components.FieldInputs.image_picker_flags(opts).hotspot,
      alt: BarkparkWeb.Components.FieldInputs.image_picker_flags(opts).alt,
      value_shape: BarkparkWeb.Components.FieldInputs.image_value_shape(opts),
      # Picker context (task-7ea6f41cede5ee97): the preview of a Sanity image
      # id and the library read the field's own dataset and scope.
      dataset: Map.get(assigns, :dataset) || "production",
      scope_prefix: Map.get(assigns, :scope_prefix) || "",
      api_token_raw: Map.get(assigns, :api_token_raw) || "",
      readonly: assigns.readonly
    }

    image_subfield_input(leaf_assigns)
  end

  # Gyldendal parity E1.6 — a composite `reference` subfield mounts the same
  # bp-reference-picker a top-level reference does (several target types
  # comma-joined, Sanity's `to: [...]`), bridged into the composite's own input
  # name. Before this it fell through to a bare text input, so the twin's
  # feature card asked the author to TYPE a document id next to a type select.
  defp render_subfield(assigns, %{type: "reference"} = sub) do
    raw = Map.get(sub, :raw) || %{}
    types = BarkparkWeb.Components.FieldInputs.reference_types(raw)

    if types == [] do
      leaf_input(%{
        field: sub,
        value:
          BarkparkWeb.Components.FieldInputs.reference_id(get_value(assigns.value, sub.name, "")),
        input_name: child_path(assigns.path, sub.name),
        input_id: sub_id(assigns, sub.name),
        on_change: assigns.on_change,
        readonly: assigns.readonly
      })
    else
      value =
        BarkparkWeb.Components.FieldInputs.reference_id(get_value(assigns.value, sub.name, ""))

      {ref_filter, ref_filter_params} =
        BarkparkWeb.Components.FieldInputs.reference_filter_attrs(
          raw,
          Map.get(assigns, :root),
          nil
        )

      reference_subfield_input(%{
        ref_filter: ref_filter,
        ref_filter_params: ref_filter_params,
        input_name: child_path(assigns.path, sub.name),
        input_id: sub_id(assigns, sub.name),
        value: value,
        ref_type: Enum.join(types, ","),
        dataset: Map.get(assigns, :dataset) || "production",
        scope_prefix: Map.get(assigns, :scope_prefix) || "",
        on_change: assigns.on_change,
        readonly: assigns.readonly
      })
    end
  end

  # Fall-through for remaining v1 leaf types (string, slug, richText, …)
  defp render_subfield(assigns, sub) do
    leaf_assigns = %{
      field: sub,
      value: get_value(assigns.value, sub.name, ""),
      input_name: child_path(assigns.path, sub.name),
      input_id: leaf_id(assigns, sub),
      on_change: assigns.on_change,
      readonly: assigns.readonly,
      switch_doc: assigns[:switch_doc],
      id_segments: assigns.id_segments
    }

    leaf_input(leaf_assigns)
  end

  # Each document picker also posts its input's name and the value it was
  # drawn with (`_bp_drawn_in[]`), as a top-level one posts `_bp_drawn`: a
  # stale widget's post of the value it was drawn with is not an edit
  # (`KeptPicks`, task-7d380466631c886a).
  defp reference_subfield_input(assigns) do
    ~H"""
    <div id={"bp-ref-wrap-#{@input_id}-#{:erlang.phash2(@value)}"} phx-update="ignore" phx-hook="BarkparkFieldBridge" data-filter-params={@ref_filter_params}>
      <input type="hidden" id={"bp-ref-hidden-#{@input_id}"} name={@input_name} value={@value} phx-change={@on_change} phx-debounce="500" />
      <input :if={String.starts_with?(@input_name, "doc[")} type="hidden" name="_bp_drawn_in[]" value={Jason.encode!([@input_name, @value])} />
      <bp-reference-picker data-strings={BarkparkWeb.StudioLocale.component_strings(:reference)}
        value={@value}
        ref-type={@ref_type}
        filter={@ref_filter}
        dataset={@dataset}
        scope-prefix={@scope_prefix}
        data-bridge-target={"bp-ref-hidden-#{@input_id}"}
      ></bp-reference-picker>
    </div>
    """
  end

  # Keyed by VALUE like the reference subfield above: with an id built from the
  # input id alone, a document switch kept the previous document's ignored
  # picker and hidden input, and the next autosave posted its image here
  # (task-1a8a3e408d787608). A picked image changes the value, so the remount
  # it causes lands on the value the picker just chose.
  #
  # The id names the row by its `_key` (`row_leaf_id/2`), so the wrapper goes with
  # its row. By the row's index, two rows without a picture kept each other's
  # picker when they changed places, and a picture chosen meanwhile went to the
  # wrong one. Only the wrapper is patched: `data-pick-subfield` says which place
  # the row has now, and bp-rt-rename.js gives the inputs inside that name.
  defp image_subfield_input(assigns) do
    ~H"""
    <div id={"bp-mp-wrap-#{@input_id}-#{:erlang.phash2(@value)}"} phx-update="ignore" phx-hook="BarkparkFieldBridge" data-pick-subfield={@input_name}>
      <input type="hidden" id={"bp-mp-hidden-#{@input_id}"} name={@input_name} value={@value} phx-debounce="500" />
      <input :if={String.starts_with?(@input_name, "doc[")} type="hidden" name="_bp_drawn_in[]" value={Jason.encode!([@input_name, @value])} />
      <bp-media-picker data-strings={BarkparkWeb.StudioLocale.component_strings(:media)}
        value={@value}
        dataset={@dataset}
        scope-prefix={@scope_prefix}
        data-token={@api_token_raw}
        value-shape={@value_shape}
        data-bridge-target={"bp-mp-hidden-#{@input_id}"}
        hotspot={@hotspot}
        alt={@alt}
      ></bp-media-picker>
    </div>
    """
  end

  # A composite boolean renders the SAME labeled switch a top-level boolean
  # does (FieldInputs) — the bare `.bp-input` checkbox stretched to a 32px
  # box, the "giant checkmark" of the twin's feature card (Gyldendal E1.5).
  defp leaf_input(%{field: %{type: "boolean"}} = assigns) do
    # An absent subfield shows its declared `default`; the save keeps it
    # absent while the switch still shows that default (task-d89926b8afd3dcb9).
    checked =
      if assigns.value in ["", nil],
        do: Barkpark.Content.Forms.boolean_default(Map.get(assigns.field, :raw) || %{}),
        else: truthy?(assigns.value)

    assigns = Map.put(assigns, :checked, checked)

    ~H"""
    <label class="form-switch bp-input-checkbox">
      <input type="hidden" name={@input_name} value="false" />
      <input
        type="checkbox"
        id={@input_id}
        name={@input_name}
        value="true"
        checked={@checked}
        data-switch-value={to_string(@checked)}
        data-switch-doc={@switch_doc}
        data-switch-row={switch_row_identity(@id_segments, @field.name)}
        phx-change={@on_change}
        disabled={@readonly}
      />
      <span class="form-switch-track" aria-hidden="true"></span>
      <%!-- Both words ship and CSS `:checked` shows the true one, so the word
            follows a click before any re-render, in the Studio language
            (task-70fd7cef5d0266aa). aria-hidden: the checkbox announces its state. --%>
      <span class="form-switch-state" aria-hidden="true"><span class="form-switch-state-off"><%= gettext("Off") %></span><span class="form-switch-state-on"><%= gettext("On") %></span></span>
    </label>
    """
  end

  defp leaf_input(%{field: %{type: "string", name: name}} = assigns) do
    if numeric_name?(name) do
      ~H"""
      <input
        type="text"
        inputmode="numeric"
        pattern="-?[0-9]+(\.[0-9]+)?"
        class="bp-input bp-input-numeric"
        id={@input_id}
        name={@input_name}
        value={to_string(@value || "")}
        phx-change={@on_change}
        disabled={@readonly}
      />
      """
    else
      ~H"""
      <input
        type="text"
        class="bp-input"
        id={@input_id}
        name={@input_name}
        value={to_string(@value || "")}
        phx-change={@on_change}
        disabled={@readonly}
      />
      """
    end
  end

  # A datetime subfield: the same hidden-value + local picker pair as the
  # top-level datetime input (owner ruling #46, BarkparkDatetimeField).
  # The subfield's <label for> names the hidden input, so the picker the
  # author types into carries the same title as its own aria-label.
  defp leaf_input(%{field: %{type: "datetime"}} = assigns) do
    ~H"""
    <span id={"#{@input_id}-dt"} phx-hook="BarkparkDatetimeField" class="bp-datetime-field" data-value={to_string(@value || "")}>
      <input
        type="hidden"
        name={@input_name}
        value={to_string(@value || "")}
        data-datetime-value
        phx-change={@on_change}
        disabled={@readonly}
      />
      <%!-- Ignored by LiveView patches, which reset a picker with no value
            attribute (task-cf45242ef3477fba); see FieldInputs' datetime. The
            subfield's id is on the picker, the control its label reaches. --%>
      <span id={"#{@input_id}-dt-pick"} phx-update="ignore" class="bp-datetime-picker">
        <input
          type="datetime-local"
          id={@input_id}
          class="bp-input"
          aria-label={title_for(@field)}
          disabled={@readonly}
        />
      </span>
    </span>
    """
  end

  # A date subfield: a native date picker on the stored "YYYY-MM-DD"
  # (task-cf45242ef3477fba), as the top-level date input.
  defp leaf_input(%{field: %{type: "date"}} = assigns) do
    assigns = Map.put(assigns, :day, Barkpark.Content.Forms.date_form_value(assigns.value))

    ~H"""
    <input
      type="date"
      class="bp-input"
      id={@input_id}
      name={@input_name}
      value={@day}
      aria-label={title_for(@field)}
      phx-change={@on_change}
      disabled={@readonly}
    />
    """
  end

  # A colour subfield, as the top-level one (`FieldInputs`): the hidden input
  # carries the stored text, and the picker beside it posts nothing. A native
  # picker with a name posts the colour in lower case, and black for one that
  # was never set, with every change of the form (task-d044767b9fb2b1f4).
  defp leaf_input(%{field: %{type: "color"}} = assigns) do
    assigns = Map.put(assigns, :stored, to_string(assigns.value || ""))

    ~H"""
    <span id={"#{@input_id}-color"} phx-hook="BarkparkColorField" data-value={@stored} data-doc={colour_of(assigns)} style="display:flex;align-items:center;gap:10px;">
      <input type="hidden" data-color-value name={@input_name} value={@stored} phx-change={@on_change} phx-debounce="300" disabled={@readonly} />
      <input
        type="color"
        id={@input_id}
        value={if @stored == "", do: "#000000", else: @stored}
        data-color-unset={to_string(@stored == "")}
        disabled={@readonly}
        style={"width:36px;height:36px;border:1px solid var(--input);border-radius:6px;cursor:pointer;background:transparent;" <> if(@stored == "", do: "opacity:0.4;", else: "")}
      />
      <span style="font-family:var(--font-mono);font-size:13px;"><%= if @stored == "", do: gettext("No color"), else: @stored %></span>
      <button :if={@stored != "" and not @readonly} type="button" data-color-clear class="btn btn-sm" style="font-size:12px;"><%= gettext("Clear") %></button>
    </span>
    """
  end

  defp leaf_input(assigns) do
    ~H"""
    <input
      type={input_type(@field.type)}
      class="bp-input"
      id={@input_id}
      name={@input_name}
      value={to_string(@value || "")}
      phx-change={@on_change}
      disabled={@readonly}
    />
    """
  end

  # Whose colour it is: the document, and in a row the row. The page keeps a
  # colour not posted yet through a redraw only while this stays the same, so it
  # never goes to the row that came under this one's place. nil keeps none.
  defp colour_of(%{field: field, input_name: input} = assigns) do
    case {assigns[:switch_doc], switch_row_identity(assigns[:id_segments] || [], field.name)} do
      {nil, _row} -> nil
      {_doc, ""} -> nil
      {doc, nil} -> if String.match?(input, ~r/\[\d+\]/), do: nil, else: doc
      {doc, row} -> doc <> row
    end
  end

  defp child_id_segments([_ | _] = base, child), do: [child | base]
  defp child_id_segments(base, _child), do: base

  # Switches outside arrays omit the marker. An ambiguous row draws it empty.
  # nil is the unseeded ambiguous row, whose full path is unavailable.
  defp switch_row_identity(nil, _field), do: ""

  defp switch_row_identity(base, field) do
    cond do
      Enum.any?(base, &is_integer/1) -> ""
      Enum.any?(base, &is_list/1) -> DomId.identity([field | base])
      true -> nil
    end
  end

  # Name-based heuristic: ONIX types numeric fields as `string` (e.g.
  # `priceAmount`, `editionNumber`, `prizeYear`, ~30 fields). Renderer
  # detects them by name suffix or exact match and emits `inputmode="numeric"`
  # + a `.bp-input-numeric` class hook so mobile keyboards switch to digits
  # and CSS can render the input visually distinct (monospace, right-aligned).
  # The pattern is a soft hint enforced on submit, not blur — won't block
  # typing. This is a renderer-only heuristic: schema does NOT declare a
  # `numeric:` flag; deleting this helper fully reverts behaviour.
  @numeric_suffixes ~w(Count Number Year Amount Percent)
  @numeric_names ~w(quantity weeks days pageRun extentValue priceAmount taxRate)

  defp numeric_name?(name) when is_binary(name) do
    name in @numeric_names or
      Enum.any?(@numeric_suffixes, fn suf -> String.ends_with?(name, suf) end)
  end

  defp numeric_name?(_), do: false

  defp truthy?(true), do: true
  defp truthy?("true"), do: true
  defp truthy?(1), do: true
  defp truthy?("1"), do: true
  defp truthy?("on"), do: true
  defp truthy?(_), do: false

  # Depth of the current composite within the form. Splits on `.` and `[`,
  # drops the `doc` envelope, counts remaining segments. Examples:
  #
  #   ""                                   -> 0
  #   "doc[titleDetail]"                   -> 1
  #   "doc[contributors][0]"               -> 2
  #   "doc[productSupplies][0].market"     -> 3
  defp path_depth(""), do: 0

  defp path_depth(path) when is_binary(path) do
    path
    |> String.split(["[", "."], trim: true)
    |> Enum.map(&String.trim_trailing(&1, "]"))
    |> Enum.reject(&(&1 == "" or &1 == "doc"))
    |> length()
  end

  defp path_depth(_), do: 0

  defp select_input(assigns) do
    ~H"""
    <select
      class="bp-input bp-input-select"
      id={@input_id}
      name={@input_name}
      phx-change={@on_change}
      disabled={@readonly}
    >
      <option value="" selected={is_nil(@value) or @value == ""}><%= gettext("— Select —") %></option>
      <%= for opt <- @options do %>
        <option value={opt.value} selected={to_string(@value) == opt.value}>
          <%= opt.label %>
        </option>
      <% end %>
    </select>
    """
  end

  defp radio_input(assigns) do
    ~H"""
    <div class="form-radio-group" role="radiogroup" id={@input_id}>
      <%= for opt <- @options do %>
        <label class="form-radio">
          <input
            type="radio"
            name={@input_name}
            value={opt.value}
            checked={to_string(@value) == opt.value}
            phx-change={@on_change}
            disabled={@readonly}
          />
          <span><%= opt.label %></span>
        </label>
      <% end %>
    </div>
    """
  end

  @doc false
  def textarea_input(assigns) do
    assigns = Map.put_new(assigns, :row_label, nil)

    # HTML discards the first newline after <textarea>. Supply one to keep a blank first line.
    ~H"""
    <textarea
      class="bp-input bp-textarea"
      id={@input_id}
      name={@input_name}
      rows={@rows}
      aria-label={@row_label}
      phx-change={@on_change}
      disabled={@readonly}
    ><%= "\n" <> to_string(@value || "") %></textarea>
    """
  end

  # Normalize `options` list (raw strings or `%{value, label}` maps) into
  # `[%{value, label}]` for select rendering.
  # Sanity's `options: {list: […]}` carries the same list.
  defp select_options(%{options: opts}) when is_list(opts) or is_map(opts),
    do:
      opts |> Barkpark.Content.SelectOptions.list() |> Barkpark.Content.SelectOptions.normalize()

  defp select_options(_), do: []

  # Textarea height for a `text` field, top-level map or subfield struct.
  # Sanity declares `rows` on the field; a parsed subfield keeps it only in
  # `raw`. `options.rows` is read too. A positive integer, else 3.
  @doc false
  def text_rows(field) when is_map(field) do
    raw = map_or_empty(Map.get(field, :raw))
    opts = map_or_empty(Map.get(field, :options) || Map.get(field, "options"))

    [Map.get(field, :rows), Map.get(field, "rows"), raw["rows"], opts["rows"], opts[:rows]]
    |> Enum.find(3, &(is_integer(&1) and &1 > 0))
  end

  def text_rows(_), do: 3

  defp map_or_empty(m) when is_map(m), do: m
  defp map_or_empty(_), do: %{}

  defp title_for(%{title: t}) when is_binary(t) and t != "", do: t
  defp title_for(%{name: n}) when is_binary(n), do: humanize(n)
  defp title_for(_), do: ""

  # Gyldendal parity E1.5 — Sanity-shaped render metadata read off the raw
  # field map (`description`, `groups`, `group`); absent ⇒ nil/[] and the
  # markup is byte-identical to before.
  @doc false
  def description_for(%{raw: %{"description" => d}}) when is_binary(d) and d != "", do: d
  def description_for(%{"description" => d}) when is_binary(d) and d != "", do: d
  def description_for(_), do: nil

  defp groups_for(%{raw: %{"groups" => groups}}) when is_list(groups),
    do: Enum.filter(groups, &(is_map(&1) and is_binary(&1["name"])))

  defp groups_for(_), do: []

  defp default_group([]), do: nil

  defp default_group(groups) do
    case Enum.find(groups, &(&1["default"] == true)) do
      %{"name" => n} -> n
      _ -> hd(groups)["name"]
    end
  end

  defp subfield_group(%{raw: %{"group" => g}}) when is_binary(g), do: g
  defp subfield_group(_), do: nil

  # Extracts the ONIX element name from a sub-field. Handles atom-keyed
  # `%Field{}` structs (post-adapter, the normal v2 path) and string-keyed
  # raw maps (book.json passthrough). Returns nil when no onix.element is
  # declared so the caller can render conditionally.
  defp onix_element(%{onix: %{} = o}), do: Map.get(o, "element") || Map.get(o, :element)
  defp onix_element(%{"onix" => %{} = o}), do: Map.get(o, "element") || Map.get(o, :element)
  defp onix_element(_), do: nil

  defp humanize(name) do
    name
    |> String.replace(~r/[_\-]+/, " ")
    |> String.split(" ", trim: true)
    |> Enum.map_join(" ", &String.capitalize/1)
  end

  defp get_value(map, key, default) when is_map(map) do
    Map.get(map, key, Map.get(map, to_string(key), default))
  end

  defp get_value(_, _, default), do: default

  defp nested_errors(errors, key) when is_map(errors) do
    case Map.get(errors, key) do
      sub when is_map(sub) -> sub
      list when is_list(list) -> %{__self__: list}
      _ -> %{}
    end
  end

  defp nested_errors(_, _), do: %{}

  # A subfield's OWN findings out of a `Validation.check_tree/3` subtree: a
  # leaf is a list, a composite/array node keeps its own under `:__self__`.
  defp own_findings(findings, key) when is_map(findings) do
    case Map.get(findings, key) do
      list when is_list(list) -> list
      %{__self__: list} when is_list(list) -> list
      _ -> []
    end
  end

  defp own_findings(_, _), do: []

  # Every row key on the way to a row rich text, its own row's left out,
  # when the document (`root`) is known; nil without it. Two sections whose
  # items share a key (a duplicated section) kept their editors' ids when
  # they swapped, so each page kept the other section's text in its slot
  # (task-d7a6ed432944fff5), and their owner entries named each other's draw
  # (task-1a748ef7bc04ae49).
  defp outer_keys(%{root: %{} = root, path: path}, name),
    do: RowDraws.outer_keys(root, FieldPath.parse_path(child_path(path, name)))

  defp outer_keys(_assigns, _name), do: nil

  # The desk names a language's input by its path (`id_base`).
  defp language_row_id(%{id_base: base}, _name) when is_binary(base), do: nil

  defp language_row_id(assigns, name),
    do: rt_input_id(assigns, name, get_value(assigns.value, "_key", nil))

  defp mount_suffix(assigns) do
    case RowMounts.count(Map.get(assigns, :row_mounts), assigns.path) do
      0 -> ""
      n -> "-m#{n}"
    end
  end

  # The owner entry the editor posts (`UnderLock`): its input name, its row's
  # `_key`, the digest of the HTML drawn, and, in a row inside another row,
  # the outer row keys. An object's or a top-level row's entry has none and
  # keeps its three elements.
  defp owner_entry(name, key, html, outer) do
    entry = [name, key, TextConfirmed.digest(html)]
    Jason.encode!(if(outer in [nil, []], do: entry, else: entry ++ [outer]))
  end

  defp child_path("", child), do: child
  defp child_path(parent, child), do: "#{parent}.#{child}"

  # A codelist in a document's object over a stored value that is no code (a
  # number, an object, a list) is drawn as none and marked kept: put in an
  # input's `value` an object raised, and a list was drawn as its codes run
  # together and posted back as that string (task-ab428bfe4bb189f9). Only a
  # document path (`doc[meta].code`) qualifies: the save keeps the stored
  # value under an empty dotted one unless that field is the post's `_target`
  # (`Handlers.Fields`), so an edit elsewhere leaves it. A paper block's
  # composite (path `code`) writes whatever its controls post, and a Portable
  # Text block's dialog (`doc[__object]`, `ObjectBlocks`) keeps a posted
  # value over a stored one, so both are drawn as before. A number is still
  # handed on: only the tree draws it as none (`CodelistField`).
  defp kept_code?("doc[__object]" <> _, _value), do: false
  defp kept_code?("doc[" <> _, value), do: not (is_nil(value) or is_binary(value))
  defp kept_code?(_path, _value), do: false

  # DOM id for a subfield input + its label `for`. Must be UNIQUE across the
  # whole form — when a composite is the element type of an arrayOf, the same
  # `field.name`/`sub.name` pair repeats for every row, so a path-free
  # `"f-<field>-<sub>"` collides (`f-contributor-name` on every row → LiveView
  # raises on duplicate ids). We therefore fold in the `path` prefix (already
  # row-unique: `[0]`, `[1]`, …) and sanitise non-id chars (`.`, `[`, `]`) to
  # `-`. With an empty path (a top-level composite) this is byte-equivalent to
  # the old `"f-<field>-<sub>"` shape, so non-array composites are unchanged.
  # A subfield's input id: its bare path in the desk (`cta.kind`), else the
  # `f-…` id built from the form path.
  defp sub_id(%{id_base: base} = assigns, child) when is_binary(base),
    do: child_id_base(assigns, child)

  defp sub_id(assigns, child), do: input_id(assigns.path, assigns.field.name, child)

  # task-7fbf731712a3ab96: a keyed row's text inputs keep their ids wherever
  # the row goes, as its rich text does (`rt_input_id/3`). The page matches
  # elements by id, so an input named by its row's index stayed in that
  # place when B put a row in front of A's: A's focused input, with A's
  # words and caret, went into B's new row, and A's next key wrote there.
  # A page drawn before this (its row strings by index) rejoins with
  # `row_index_ids` (`RowMounts.drawn/1`) and keeps its ids.
  defp row_leaf_id(%{row_mounts: %{row_index_ids: true}} = assigns, child),
    do: sub_id(assigns, child)

  defp row_leaf_id(assigns, child),
    do: rt_input_id(assigns, child, get_value(assigns.value, "_key", nil))

  # Typed rows keep their switches by key. A literal dotted name also needs
  # the segment identity, even when the switch sits outside an array.
  defp leaf_id(%{id_base: nil, id_segments: [_ | _] = base} = assigns, %{
         type: "boolean",
         name: name
       }) do
    segments = [name | base]

    cond do
      DomId.dotted?(segments) -> "bp-switch-" <> DomId.encode(DomId.identity(segments))
      is_binary(assigns.switch_doc) -> keyed_switch_id(assigns, name)
      true -> row_leaf_id(assigns, name)
    end
  end

  defp leaf_id(assigns, sub), do: row_leaf_id(assigns, sub.name)

  defp keyed_switch_id(assigns, name) do
    case switch_row_identity(assigns.id_segments, name) do
      identity when identity not in [nil, ""] -> "bp-switch-" <> DomId.encode(identity)
      _ -> row_leaf_id(assigns, name)
    end
  end

  # The label's `for` matches the id rendered by the subfield.
  defp label_for(assigns, %{type: type} = sub)
       when type in ~w(composite arrayOf codelist localizedText image reference),
       do: sub_id(assigns, sub.name)

  defp label_for(assigns, sub), do: leaf_id(assigns, sub)

  # A row's rich text editor. In the desk's dialog a key rows share was
  # named by the row's index (`ArrayField.item_stem/4`), so another editor's
  # save that added or dropped a copy of A's row flipped the editor's id
  # and the page drew it anew without A's last words
  # (task-65892f12368a60c3). It is told apart by its copy there too, the
  # first under the id the key has alone: `rows[_key=="k"]`, then
  # `rows[_key=="k"]~1`. Its text inputs keep the dialog's paths. A page
  # drawn before this (`dialog_index_ids`) keeps the index.
  defp rt_editor_id(%{id_base: base} = assigns, child, key) when is_binary(base) do
    case dialog_copy_base(assigns, base, key) do
      nil -> sub_id(assigns, child)
      copy -> child_id_base(%{id_base: copy}, child)
    end
  end

  defp rt_editor_id(assigns, child, key), do: rt_input_id(assigns, child, key)

  defp dialog_copy_base(%{root: %{} = root, path: path} = assigns, base, key)
       when is_binary(path) and is_binary(key) and key != "" do
    at = FieldPath.parse_path(path)

    with false <- match?(%{dialog_index_ids: true}, Map.get(assigns, :row_mounts)),
         [_ | _] <- at,
         i when is_integer(i) <- List.last(at),
         rows when is_list(rows) <- FormPath.get(root, Enum.drop(at, -1)),
         %{"_key" => ^key} <- Enum.at(rows, i),
         true <- Enum.count(rows, &match?(%{"_key" => ^key}, &1)) > 1,
         true <- String.ends_with?(base, "[#{i}]") do
      n = rows |> Enum.take(i) |> Enum.count(&match?(%{"_key" => ^key}, &1))
      stem = String.replace_suffix(base, "[#{i}]", ~s([_key=="#{key}"]))
      if n == 0, do: stem, else: "#{stem}~#{n}"
    else
      _ -> nil
    end
  end

  defp dialog_copy_base(_assigns, _base, _key), do: nil

  # A keyed row's rich text keeps its ids wherever the row goes
  # (task-3b4ece996f6d66fe). With the row's index in them, another editor's
  # move gave the moved row's editor a new id, so the page drew a new editor
  # with the form's text: A's words the form had not taken yet were gone
  # from A's page, and A's next keystroke saved over them. A row another
  # comes to sit under still gets a new id (another key); a key two rows
  # share is told apart by its copy (`row_token/3`). The desk's dialog names its
  # inputs by key already (`id_base`).
  defp rt_input_id(%{id_base: base} = assigns, child, _key) when is_binary(base),
    do: sub_id(assigns, child)

  # A page drawn before this, rejoined after a deploy (`RejoinForm.loaded/1`).
  defp rt_input_id(%{row_mounts: %{index_ids: true}} = assigns, child, _key),
    do: sub_id(assigns, child)

  #
  # Each row the path goes through is named by its key too, where the key is
  # that row's alone (task-7955122ee0f2522c): with the outer row's index in
  # it, another editor's move of the outer rows gave an inner row's editor a
  # new id, and A's words in it went the same way. An outer row with no key
  # keeps its index. A page drawn before this, rejoined
  # after a deploy (`outer_index_ids`, `RejoinForm.loaded/1`), keeps the
  # outer indexes it drew.
  defp rt_input_id(%{root: %{} = root, path: path} = assigns, child, key)
       when is_binary(path) and is_binary(key) and key != "" do
    at = FieldPath.parse_path(path)
    mounts = Map.get(assigns, :row_mounts) || %{}

    with [_ | _] <- at,
         i when is_integer(i) <- List.last(at),
         rows when is_list(rows) <- FormPath.get(root, Enum.drop(at, -1)),
         own when is_binary(own) <- row_token(rows, i, mounts) do
      keyed =
        if match?(%{outer_index_ids: true}, mounts),
          do: String.replace(path, ~r/\[#{i}\]$/, own),
          else: keyed_path(path, at, root, mounts, own)

      input_id(keyed, assigns.field.name, child)
    else
      _ -> sub_id(assigns, child)
    end
  end

  defp rt_input_id(assigns, child, _key), do: sub_id(assigns, child)

  # The row at `i` of `rows` by its `_key`: `[k<hash>]`. A key other rows
  # have too is told apart by which copy of it the row is, `[k<hash>_<n>]`
  # for the n-th after the first (task-11d684cdb7f6fdaa): by its index, the
  # id flipped when another editor added or dropped a copy, and A's editor
  # was drawn anew without A's last words. The first copy keeps the id it
  # had alone, so a copy put after A's row leaves A's editor be. nil for a
  # row with no key, and for a shared key on a page drawn before this
  # (`shared_index_ids`, `RejoinForm.loaded/1`), which drew it by index.
  defp row_token(rows, i, mounts) do
    case Enum.at(rows, i) do
      %{"_key" => k} when is_binary(k) and k != "" ->
        n = rows |> Enum.take(i) |> Enum.count(&match?(%{"_key" => ^k}, &1))
        shared? = n > 0 or Enum.count(rows, &match?(%{"_key" => ^k}, &1)) > 1

        cond do
          shared? and match?(%{shared_index_ids: true}, mounts) -> nil
          n == 0 -> "[k#{:erlang.phash2(k)}]"
          true -> "[k#{:erlang.phash2(k)}_#{n}]"
        end

      _ ->
        nil
    end
  end

  # `path` with each row index it holds put as its row's token
  # (`row_token/3`), or the index for a row with none; `own` is the last
  # row's, or nil (then a path that does not parse so is nil). Each `[n]` of
  # the path is one integer of `at`, in order.
  defp keyed_path(path, at, root, mounts, own) do
    tokens =
      for {i, n} <- Enum.with_index(at), is_integer(i) do
        rows = FormPath.get(root, Enum.take(at, n))
        (is_list(rows) && row_token(rows, i, mounts)) || "[#{i}]"
      end

    parts = Regex.split(~r/\[\d+\]/, path, include_captures: true)
    slots = Enum.count(parts, &Regex.match?(~r/^\[\d+\]$/, &1))

    if slots == length(tokens) do
      parts
      |> Enum.map_reduce(tokens, fn part, left ->
        if Regex.match?(~r/^\[\d+\]$/, part), do: {hd(left), tl(left)}, else: {part, left}
      end)
      |> elem(0)
      |> Enum.join()
    else
      own && String.replace(path, ~r/\[#{List.last(at)}\]$/, own)
    end
  end

  @doc """
  An array's `path` with each row index it holds put as its row's token
  (`row_token/3`), or the index for a row with none, for the ids of the
  array's item containers (`ArrayField`, task-8fcca3149813ccb9): an inner
  item keeps its container, and the open state the browser keeps on it,
  when another editor moves the outer rows. A page drawn before this
  (`item_index_ids`, `RejoinForm.loaded/1`) keeps the indexes it drew.
  """
  def outer_keyed_path(path, root, mounts) when is_binary(path) and is_map(root) do
    at = FieldPath.parse_path(path)

    if match?(%{item_index_ids: true}, mounts) or not Enum.any?(at, &is_integer/1),
      do: path,
      else: keyed_path(path, at, root, mounts || %{}, nil) || path
  end

  def outer_keyed_path(path, _root, _mounts), do: path

  defp child_id_base(%{id_base: base}, child) when is_binary(base),
    do: base <> "." <> DomId.desk_segment(to_string(child))

  defp child_id_base(_assigns, _child), do: nil

  defp tabs_id(assigns) do
    segments = assigns.id_segments || []

    if DomId.dotted?(segments),
      do: "bp-obj-tabs-:" <> DomId.encode(DomId.identity(segments)),
      else: "bp-obj-tabs-" <> sanitize_id("#{assigns.path}-#{assigns.field.name}")
  end

  defp input_id(path, parent, child) do
    prefix =
      case to_string(path || "") do
        "" -> ""
        p -> sanitize_id(p) <> "-"
      end

    "f-#{prefix}#{parent}-#{child}"
  end

  defp sanitize_id(s) do
    s
    |> String.replace(~r/[\[\].]+/, "-")
    |> String.trim("-")
  end

  defp input_type("boolean"), do: "checkbox"
  defp input_type("datetime"), do: "datetime-local"
  defp input_type(_), do: "text"
end
