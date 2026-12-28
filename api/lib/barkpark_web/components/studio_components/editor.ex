defmodule BarkparkWeb.StudioComponents.Editor do
  @moduledoc """
  Studio editor-pane **core** — the document header, field wrappers and
  renderer, the editor shell, doc-action buttons, cross-field validation
  banner, and schema-group helpers. The secondary chrome (bulk action
  bar, secondary-pane card + picker, presence-nav overlay) lives in the
  sibling `BarkparkWeb.StudioComponents.EditorFields`. Extracted from the
  former monolithic `BarkparkWeb.StudioComponents`; both halves are
  re-exported there as a thin facade so every call site keeps working
  unchanged.
  """
  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  alias Phoenix.LiveView.JS

  import BarkparkWeb.Icons

  alias BarkparkWeb.Studio.StudioLive.Handlers.Views
  alias BarkparkWeb.Studio.StudioLive.Paths

  alias BarkparkWeb.Components.FieldInputs
  alias BarkparkWeb.Components.Fields.Visibility
  alias BarkparkWeb.Studio.Desk.FieldGroups
  alias BarkparkWeb.Studio.Desk.Fieldsets
  alias BarkparkWeb.Studio.Plugins.Adapter, as: PluginAdapter

  @doc """
  Sanity-style document chrome header for the editor pane. Emits the
  legacy `<div class="pane-header editor-header">` markup so it can
  replace StudioLive's former hand-rolled header byte-identically
  (it is emitted from `studio_editor_shell/1` today). The component was originally also consumed by the
  plugin BookView / BookEditor LVs (removed in Goal `barkpark-zdy`);
  StudioLive is the sole caller today. The corresponding CSS lives in
  `root.html.heex` (hoisted from StudioLive's inline `<style>`).

  Attributes:
    * `:dataset`   — (required) string, current dataset name. Carried
                     so callers can compose other links if needed.
    * `:title`     — (required) document title text.
    * `:back_href` — (optional) when present, render a `←` arrow link
                     before the status pill (used by plugin LVs;
                     StudioLive omits this).

  Slots:
    * `:status_pill` — small badge rendered before the title (e.g.
                       Draft/Published). Matches the legacy badge
                       slot order in `editor-header`.
    * `:presence`    — presence-dot block rendered after the title
                       (StudioLive only — plugin LVs leave empty).
    * `:meta`        — extra inline meta tokens (e.g. _id, _type,
                       timestamps). Rendered as a small muted row at
                       the end of the left flex container; empty for
                       StudioLive (no rendered output) so byte-identity
                       holds.
    * `:actions`     — top-right action buttons (History/Delete/
                       Publish in StudioLive; previously Bokbasen/
                       ONIX export and Open-in-editor in the removed
                       plugin LVs). Slot contents render verbatim —
                       preserve any `data-test-id` attributes.
  """
  attr :dataset, :string, required: true
  attr :title, :string, required: true
  attr :back_href, :string, default: nil
  # spd-bl-focus-after-select — when true, this header is the focus target
  # for the navigation that just opened the document: at narrow/phone a
  # Structure-row select DESTROYS the clicked row (strip/hidden), so focus
  # falls to <body> unless the opened document itself catches it. Same
  # tabindex="-1" + phx-mounted={JS.focus()} idiom pane_column/1 pins for
  # expand-pane (absent by default, so an initial load never steals focus).
  attr :focus_on_mount, :boolean, default: false

  slot :status_pill
  slot :presence
  slot :meta
  slot :actions

  def document_header(assigns) do
    ~H"""
    <%!-- tabindex stays on, so the header is always a focus target: the
          one-shot `phx-mounted` mark is spent by the next width-bucket
          report, and a desk search hit's live navigation focuses it from the
          client (`bp:focus-doc-header`) with no mark at all. --%>
    <div
      class="pane-header editor-header"
      tabindex="-1"
      phx-mounted={@focus_on_mount && JS.focus()}
    >
      <%!-- spd-b35: `min-width: 0` + `max-width: 70%` are LOAD-BEARING, not
            cosmetics. Without them this group's flex base size is its
            max-content width (the title is `white-space: nowrap`, so its own
            `min-width: auto` floor is the WHOLE string) while the actions group
            below has `flex-basis: 0`. Once the title alone exceeds the header,
            free space goes negative and the shrink phase distributes by
            flex-shrink x flex-basis — the actions' scaled shrink factor is
            1 x 0 = 0, so the title keeps every pixel and the action bar
            resolves to a ZERO-WIDTH box. Its buttons then still have
            non-empty layout boxes (clipped by `bp-overflow-menu`'s
            `overflow: hidden`, spilled leftwards by `justify-content:
            flex-end`) sitting on top of the title and the presence dots, so
            every real-mouse click on a doc action hit-tests to
            `.pane-header-title` or `.presence-dot` instead. Capping this group
            keeps the leftover space positive, so the actions always get a
            real, content-independent width and the title ellipsises instead.
            Measured before/after in Chrome across {short,long} title x
            {0,1,3} dots x {1400,1280,760,520,360,260}px: 22/36 -> 36/36. --%>
      <div style="display: flex; align-items: center; gap: 8px; min-width: 0; max-width: 70%;">
        <%= if @back_href do %>
          <a href={@back_href} class="btn btn-ghost btn-sm" aria-label={gettext("Back to Studio")}>&larr;</a>
        <% end %>
        <%= render_slot(@status_pill) %>
        <%!-- The document's heading for screen readers (task-50c06dba12b3e908);
              the visible title stays the span its pins and CSS expect. --%>
        <h1 class="sr-only"><%= @title %></h1>
        <span class="pane-header-title"><%= @title %></span>
        <%= render_slot(@presence) %>
        <%= if @meta != [] do %>
          <div class="editor-header-meta" style="font-size: 11px; color: var(--fg-dim); display: flex; gap: 12px; flex-wrap: wrap; margin-left: 4px;">
            <%= render_slot(@meta) %>
          </div>
        <% end %>
      </div>
      <div style="display: flex; gap: 6px; min-width: 0; flex: 1; justify-content: flex-end;">
        <%= render_slot(@actions) %>
      </div>
    </div>
    """
  end

  @doc """
  Wrapper for a single field row in the editor body. Emits the legacy
  `<div class="editor-field">` markup with `<label class="editor-field-label">`
  containing the field title, optional `*` required indicator, and
  optional type pill. The wrapper also carries `field`, the class Sanity's
  Studio (and the specs) find a field by. Used by StudioLive (line 1143 + 1159) and plugin
  LVs to keep field rhythm consistent. CSS in `root.html.heex`.

  Attributes:
    * `:label`    — (required) field label text.
    * `:type`     — (optional) field type tag (e.g. "string", "image");
                     when set renders the small `editor-field-type`
                     pill next to the label.
    * `:required` — (optional, default false) renders a `*` indicator.
    * `:errors`   — (optional, default []) list of error strings; when
                     non-empty adds the `has-error` class and renders a
                     `<div class="field-errors">` below the input.

  Default slot: the input/control itself.
  """
  attr :label, :string, required: true
  attr :type, :string, default: nil
  attr :required, :boolean, default: false
  attr :errors, :list, default: []
  # Gyldendal parity E1.6 — warning-level findings (schema `"level": "warning"`
  # rules): rendered under the input like errors, in the warning colour, and
  # never a gate. `has-warning` on the wrapper, no `has-error`.
  attr :warnings, :list, default: []
  attr :onix_element, :string, default: nil
  # Gyldendal parity E1.5 — the schema field's `description`, rendered as
  # Sanity does: muted helper text directly under the title, above the input.
  attr :description, :string, default: nil
  # The id of the control this label names (`<label for>`), so a screen reader
  # announces the field title on focus. nil when the field has no single
  # labelable control (`FieldInputs.label_target/3`).
  attr :for, :string, default: nil
  # R19b: in the desk an image field is a `<fieldset class="field">` with a
  # `<legend>`, as Sanity draws an object field (TanStack `Fields.tsx`).
  attr :fieldset, :boolean, default: false
  # The desk shows no "*" (TanStack's form has none) and hides it from screen
  # readers too. The label says "required" in words instead (sr-only), for
  # every control: a boolean, image, reference, rich text or color field has
  # no `aria-required` of its own. A text input that has one is read
  # "required" twice; that is the price of no field going silent.
  attr :mark_hidden, :boolean, default: false
  # The desk's Field actions menu and change bar place (`Desk.FieldSlots`):
  # `FieldSlots.of/2`, the schema field they are for and the editor's
  # capabilities. Nothing is drawn without it.
  attr :slots, :any, default: false
  slot :inner_block, required: true

  def editor_field(assigns) do
    ~H"""
    <.dynamic_tag tag_name={if @fieldset, do: "fieldset", else: "div"} class={"editor-field field #{if @errors != [], do: "has-error"} #{if @warnings != [], do: "has-warning"}"}>
      <%= if @fieldset do %><legend class="editor-field-label">
        <%= @label %>
        <BarkparkWeb.Studio.Desk.FieldSlots.mark :if={@slots} {@slots} />
        <%= if @required do %><span class="field-required" aria-hidden={@mark_hidden && "true"}>*</span><span :if={@mark_hidden} class="sr-only"><%= gettext("required") %></span><% end %>
        <%= if @type do %><span class="editor-field-type"><%= @type %></span><% end %>
      </legend><% else %><label class="editor-field-label" for={@for}>
        <%= @label %>
        <BarkparkWeb.Studio.Desk.FieldSlots.mark :if={@slots} {@slots} />
        <%= if @required do %><span class="field-required" aria-hidden={@mark_hidden && "true"}>*</span><span :if={@mark_hidden} class="sr-only"><%= gettext("required") %></span><% end %>
        <%= if @type do %><span class="editor-field-type"><%= @type %></span><% end %>
      </label><% end %>
      <BarkparkWeb.Studio.Desk.FieldSlots.slots :if={@slots} {@slots} />
      <p :if={@description} class="editor-field-description"><%= @description %></p>
      <%= if @onix_element do %>
        <span class="bp-onix-hint" data-onix-element>
          ONIX: <code><%= @onix_element %></code>
        </span>
      <% end %>
      <%= render_slot(@inner_block) %>
      <%= if @errors != [] do %>
        <div class="field-errors"><%= Enum.join(@errors, ", ") %></div>
      <% end %>
      <%= if @warnings != [] do %>
        <div class="field-warnings" role="note"><%= Enum.join(@warnings, ", ") %></div>
      <% end %>
    </.dynamic_tag>
    """
  end

  @doc """
  The prefix of a field input's `id` (the label's `for` follows it). In the
  desk (`DeskLive`, the only host with a `:desk_base`) it is empty, so an
  input is named by its bare field path (`id="title"`), as Sanity's Studio
  names it and its specs find it (TanStack `Fields.tsx`); the desk edits
  one document at a time, so the ids cannot meet. Everywhere else it is
  `doc-field-<doc>-`.
  """
  @spec field_id_prefix(term(), map() | nil) :: String.t()
  def field_id_prefix(doc_key, parent_assigns) do
    if desk?(parent_assigns),
      do: "",
      else: "doc-field-" <> Barkpark.Content.DraftId.published_id(to_string(doc_key)) <> "-"
  end

  defp desk?(%{desk_base: base}) when is_binary(base), do: true
  defp desk?(_assigns), do: false

  # The desk's History inspector is open: the form shows every field and its
  # group tabs wait, as Sanity's (`Desk.HistoryPanel.waiting/1`).
  defp desk_groups_waiting?(%{desk_groups_waiting: true}), do: true
  defp desk_groups_waiting?(_assigns), do: false

  @doc false
  # Extract the ONIX element name from a field. Handles both atom-keyed
  # `%Field{}` structs (post-adapter) and string-keyed raw maps (book.json
  # passthrough). Returns the element string, or nil if not present.
  def onix_element(%{onix: %{} = o}), do: Map.get(o, "element") || Map.get(o, :element)
  def onix_element(%{"onix" => %{} = o}), do: Map.get(o, "element") || Map.get(o, :element)
  def onix_element(_), do: nil

  @doc """
  Centered placeholder for the editor pane when no document is loaded
  or loading failed. Emits the legacy `<div class="editor-empty">`
  markup. CSS in `root.html.heex`.

  Attributes:
    * `:message` — (required) primary message text.

  Optional `:icon` slot for a leading icon/glyph (e.g. `<.icon name="file-text">`).
  """
  attr :message, :string, required: true
  slot :icon

  def empty_editor(assigns) do
    ~H"""
    <div class="editor-empty">
      <div style="color: var(--fg-dim); text-align: center;">
        <%= if @icon != [] do %>
          <div style="margin-bottom: 12px; opacity: 0.4;"><%= render_slot(@icon) %></div>
        <% end %>
        <div class="text-sm"><%= @message %></div>
      </div>
    </div>
    """
  end

  # ── The third seam: a named document that does not resolve (spd-w19) ────────
  #
  # THE DISEASE, generalised past papers: when the desk walk cannot produce an
  # editor, the shell fell to `<.empty_editor message="Select a document to
  # edit">` — a shrug that reads identically whether the viewer selected
  # nothing, opened a deleted document, or drilled a type whose schema is not
  # installed. spd-w18 fixed the paper-body case (`unrenderable_document_notice/1`,
  # a document that RESOLVES and cannot render). This is its sibling arm: a
  # document that does not resolve at all.
  #
  # The four states are DERIVED from `(panes, nav_path)` by
  # `StudioLive.Shared.empty_editor_state/2`, because every nil-editor producer
  # in `PaneBuilder` returns a bare `nil` and is therefore indistinguishable at
  # the shell's attrs (charter D260). This component only renders what that
  # derivation named; it never re-derives and never guesses.
  #
  #   * `:not_found`        — the type is real, the id is not in this dataset.
  #   * `:no_schema`        — the id names a type with no installed schema.
  #   * `:unknown_node`     — the first path segment names no desk node at all.
  #   * `:nothing_selected` — nav_path is empty. The calm state, NOT an alert:
  #                           nothing went wrong, so nothing shouts.
  #
  # `unrenderable_content` is deliberately NOT a reason here — #7897's
  # `unrenderable_document_notice/1` owns that arm, at the resolved-document end.
  #
  # Shape copied from the one member of this family whose markup a test actually
  # pins (`unrenderable_document_notice/1`): `role="alert"` +
  # `aria-live="assertive"` + a stable `data-test-id` + the document's OWN id and
  # its REAL type + a plain-language reason + a named, focusable way out.
  #
  # THE FOCUS DESTINATION (charter D269) IS THE LANDMARK, NOT THE CONTROL.
  # D269 decided "the tabindex=-1 landmark", and the landmark is this notice's own
  # `role="alert"` container: `tabindex="-1"` sits there, so a later slice can
  # `.focus()` it and an assistive-tech user hears the WHOLE reason rather than
  # just the label of a button. It shipped on the primary recovery ANCHOR instead,
  # which was actively wrong twice over: an `<a href>` is ALREADY programmatically
  # focusable without any tabindex, so `-1` bought nothing there — and it REMOVES
  # the element from the tab order, which in the `:no_schema` and `:unknown_node`
  # arms (a single control apiece) left the only way out reachable by mouse only.
  # The recovery controls are therefore natively tabbable, in every arm.
  attr :reason, :atom, default: :nothing_selected
  attr :doc_id, :string, default: nil
  attr :doc_type, :string, default: nil
  # The type's own list URL — nil when no real type is known (`:unknown_node`),
  # in which case the primary control falls back to the desk root.
  attr :list_href, :string, default: nil
  attr :desk_href, :string, required: true
  # `:not_found` triage (Gyldendal 35c, `Shared.triage_not_found/2`): the CAUSE
  # the card names — `:absent` | `:elsewhere` | `:out_of_reach` | nil (untriaged,
  # renders as absent). Only `:elsewhere` may mention another workspace, and
  # then it NAMES it and links to the document there.
  attr :cause, :atom, default: nil
  attr :elsewhere_name, :string, default: nil
  attr :elsewhere_href, :string, default: nil
  attr :grant_scope, :string, default: nil

  def unresolved_document_notice(%{reason: :nothing_selected} = assigns) do
    ~H"""
    <%!-- With no document open this is the page's main region and carries its
          one heading, as the open editor panel does (task-6e6de3764438c5cf).
          It renders beside the pane columns, never inside one, so no landmark
          nests. --%>
    <div class="editor-empty" data-test-id="studio-editor-nothing-selected" data-reason="nothing_selected" role="main">
      <h1 class="sr-only"><%= gettext("Studio") %></h1>
      <div style="color: var(--fg-dim); text-align: center;">
        <div style="margin-bottom: 12px; opacity: 0.4;"><.icon name="file-text" size={40} /></div>
        <div class="text-sm"><%= gettext("No document is open. Pick one from the list to start editing.") %></div>
      </div>
    </div>
    """
  end

  def unresolved_document_notice(assigns) do
    ~H"""
    <%!-- Like the nothing-selected state, this card stands in for the editor
          panel, so it is the page's main region and carries its one heading.
          A wrapper holds the landmark: the card itself is the alert. --%>
    <div role="main" class="bp-unresolved-main" data-test-id="studio-unresolved-document-main">
      <div
        class="bp-paper-unrenderable"
        role="alert"
        aria-live="assertive"
        tabindex="-1"
        data-test-id="studio-unresolved-document-notice"
        data-reason={@reason}
        data-doc-id={@doc_id}
        data-doc-type={@doc_type}
        data-cause={@cause}
      >
        <h1 class="bp-paper-unrenderable-title">
          <%= gettext("Studio could not open this document.") %>
        </h1>
        <p :if={@reason == :not_found and @cause == :elsewhere} class="bp-paper-unrenderable-reason">
          <%= gettext("No %{type} with the id", type: @doc_type) %> <code><%= @doc_id %></code> <%= gettext("exists in this workspace — but a document with that id lives in the workspace") %> <strong><%= @elsewhere_name %></strong>.
        </p>
        <p :if={@cause == :out_of_reach} class="bp-paper-unrenderable-reason">
          <%= if @reason == :unknown_node do %><%= gettext("The type") %> <code><%= @doc_type %></code> <%= gettext("exists in this dataset") %><% else %><%= gettext("A %{type} with the id", type: @doc_type) %> <code><%= @doc_id %></code> <%= gettext("exists in this dataset") %><% end %>, <%= gettext("but your access grant does not cover it") %><%= if @grant_scope && @grant_scope != "" do %> (<%= gettext("it covers %{scope}", scope: @grant_scope) %>)<% end %>.
          <%= gettext("Ask whoever shared access with you to widen the grant.") %>
        </p>
        <p :if={@reason == :not_found and @cause not in [:elsewhere, :out_of_reach]} class="bp-paper-unrenderable-reason">
          <%= gettext("No %{type} with the id", type: @doc_type) %> <code><%= @doc_id %></code> <%= gettext("exists in this dataset. It may have been deleted.") %>
        </p>
        <p :if={@reason == :no_schema} class="bp-paper-unrenderable-reason">
          <%= gettext("No schema for") %> <code><%= @doc_type %></code> <%= gettext("is installed in this dataset, so Studio has no fields to show its documents with") %><%= if @doc_id && @doc_id != @doc_type do %> (<%= gettext("you asked for") %> <code><%= @doc_id %></code>)<% end %>.
          <%= gettext("Whatever is stored under that type is untouched.") %>
        </p>
        <p :if={@reason == :unknown_node and @cause != :out_of_reach} class="bp-paper-unrenderable-reason">
          <%= gettext("This desk has no section named") %> <code><%= @doc_type %></code>, <%= gettext("so the path could not be walked to a document") %><%= if @doc_id && @doc_id != @doc_type do %> (<code><%= @doc_id %></code>)<% end %>.
          <%= gettext("The link may predate a structure change, or the plugin that owned it may be disabled.") %>
        </p>
        <div class="bp-paper-unrenderable-actions">
          <a
            :if={@cause == :elsewhere and @elsewhere_href}
            href={@elsewhere_href}
            class="btn btn-primary btn-sm"
            data-test-id="studio-unresolved-open-elsewhere"
          >
            <%= gettext("Open it in %{workspace}", workspace: @elsewhere_name) %>
          </a>
          <a
            href={@list_href || @desk_href}
            class={["btn btn-sm", if(@cause == :elsewhere and @elsewhere_href, do: "btn-ghost", else: "btn-primary")]}
            data-test-id="studio-unresolved-recovery"
          >
            <%= if @list_href, do: gettext("Back to the %{type} list", type: @doc_type), else: gettext("Back to the desk") %>
          </a>
          <a
            :if={@list_href}
            href={@desk_href}
            class="btn btn-ghost btn-sm"
            data-test-id="studio-unresolved-back-to-desk"
          >
            <%= gettext("Back to the desk") %>
          </a>
        </div>
      </div>
    </div>
    """
  end

  @doc """
  Renders one schema field row: the `<.editor_field>` wrapper plus the
  v1/v2 fork that dispatches to either `FieldInputs.input/1` (v1 leaf
  controls) or `PluginAdapter.render/2` (v2 composite/arrayOf/codelist/
  localizedText). Output is byte-identical to the field-row markup
  StudioLive formerly rendered inline; the live call site is now
  `studio_editor_shell/1`.

  The plain `<input type="text" name="doc[title]">` for the title row is
  NOT a schema field and stays inline inside `studio_editor_shell/1`.

  Attributes:
    * `:field`             — (required) one schema field map.
    * `:editor_form`       — (required) form state map keyed by field name.
    * `:dataset`           — (default `"production"`) plumbed to FieldInputs.
    * `:validation_errors` — (default `%{}`) keyed by field name; values are
                              error string lists.
    * `:parent_assigns`    — (default `%{}`) full parent LV assigns map,
                              required by `PluginAdapter.render/2` for v2
                              schema fields (OnixEdit `book` etc.).
  """
  attr :field, :map, required: true
  attr :editor_form, :map, required: true
  attr :dataset, :string, default: "production"
  attr :validation_errors, :map, default: %{}
  attr :validation_warnings, :map, default: %{}
  attr :parent_assigns, :map, default: %{}
  attr :doc_key, :string, default: "doc"
  attr :doc_type, :string, default: "document"
  attr :document_rev, :string, default: nil
  # Shared.next_form_gen/2 — remounts the ignored widget wrappers when the
  # server replaced one of their values (task-c7b0565a482b9d21).
  attr :form_gen, :integer, default: 0

  def studio_field_renderer(assigns) do
    ~H"""
    <% field_name = @field["name"] %>
    <% type = @field["type"] %>
    <% rules = Barkpark.Content.Validation.rules_at(@field["validation"], :error) %>
    <% required? = rules["required"] == true %>
    <%!-- Only the field's OWN findings here; a composite / array subtree
         (Gyldendal parity E1.11) is handed to the component, which renders
         each finding under the subfield or row it names. --%>
    <% errors = own_findings(Map.get(@validation_errors, field_name, [])) ++ image_subfield_findings(@field, Map.get(@validation_errors, field_name)) %>
    <% warnings = own_findings(Map.get(@validation_warnings, field_name, [])) ++ image_subfield_findings(@field, Map.get(@validation_warnings, field_name)) %>
    <%!-- A readOnly composite shown to a non-admin takes the labelled row and
         FieldInputs' display-only clause: the v2 renderer has no readOnly
         path and would hand a member its subfield inputs
         (task-08b6c963d72ce983). --%>
    <% ro_display? = read_only_display?(@field, @parent_assigns) %>
    <%= if self_titled?(type) and not ro_display? do %>
      <%!-- v2 structural types render their own <legend>; skip outer label,
           but keep error display + onix hint as inline rows below the field. --%>
      <div class={"editor-field field editor-field-self-titled #{if errors != [], do: "has-error"} #{if warnings != [], do: "has-warning"}"}>
        <BarkparkWeb.Studio.Desk.FieldSlots.slots :if={desk?(@parent_assigns)} {BarkparkWeb.Studio.Desk.FieldSlots.of(@field, @parent_assigns)} />
        <%= if PluginAdapter.v2?(@field) do %>
          <%= PluginAdapter.render(@parent_assigns, @field) %>
        <% else %>
          <FieldInputs.input
            field={@field}
            editor_form={@editor_form}
            stored={stored_value(@parent_assigns, field_name)}
            dataset={@dataset}
            scope_prefix={Map.get(@parent_assigns, :scope_prefix, "")}
            api_token_raw={Map.get(@parent_assigns, :api_token_raw, "")}
            link_types={Map.get(@parent_assigns, :editor_link_types) || []}
            doc_key={@doc_key}
            doc_type={@doc_type}
            document_rev={blocks_rev(@field, @editor_form, @document_rev, @parent_assigns)}
            form_gen={@form_gen}
            pick_gens={Map.get(@parent_assigns, :editor_pick_gens) || %{}}
            schema_admin={BarkparkWeb.Studio.Caps.admin_affordance?(Map.get(@parent_assigns, :caps))}
          />
        <% end %>
        <%= if onix = onix_element(@field) do %>
          <span class="bp-onix-hint" data-onix-element>
            ONIX: <code><%= onix %></code>
          </span>
        <% end %>
        <%= if errors != [] do %>
          <div class="field-errors"><%= Enum.join(errors, ", ") %></div>
        <% end %>
        <%= if warnings != [] do %>
          <div class="field-warnings" role="note"><%= Enum.join(warnings, ", ") %></div>
        <% end %>
      </div>
    <% else %>
      <%!-- Gyldendal parity E1.5: the type name is NOT shown next to the
           label any more ("Kort-layout select" read as a label leak); Sanity
           never surfaces a field's type to the author. --%>
      <% label_prefix = field_id_prefix(@doc_key, @parent_assigns) %>
      <% body_in_blocks? = classic_body_in_blocks?(@field, @parent_assigns) %>
      <.editor_field
        label={@field["title"] || field_name}
        for={if body_in_blocks? or ro_display?, do: nil, else: FieldInputs.label_target(@field, @editor_form, label_prefix)}
        required={required?}
        errors={errors}
        warnings={warnings}
        onix_element={onix_element(@field)}
        description={field_description(@field)}
        fieldset={type == "image" and desk?(@parent_assigns)}
        mark_hidden={desk?(@parent_assigns)}
        slots={desk?(@parent_assigns) && BarkparkWeb.Studio.Desk.FieldSlots.of(@field, @parent_assigns)}
      >
        <%= if body_in_blocks? do %>
          <div class="bp-classic-body-blocks" data-test-id="classic-body-in-blocks" role="note">
            <% preview = classic_body_preview(@parent_assigns) %>
            <div
              :if={preview != ""}
              class="bp-classic-body-preview"
              data-test-id="classic-body-preview"
              style="margin:0 0 8px;padding:8px 10px;border:1px dashed var(--input);border-radius:6px;white-space:pre-wrap;"
            ><%= preview %></div>
            <p style="margin:0 0 8px;">
              <%= gettext("This body is written in blocks, which the Classic form cannot save. Edit it in Beta.") %>
            </p>
            <button
              type="button"
              class="btn btn-sm"
              phx-click="editor-set-mode"
              phx-value-mode="beta"
              data-test-id="classic-body-edit-in-beta"
            ><%= gettext("Edit the body in Beta") %></button>
          </div>
        <% else %>
        <%= if PluginAdapter.v2?(@field) and not ro_display? do %>
          <%= PluginAdapter.render(@parent_assigns, @field) %>
        <% else %>
          <FieldInputs.input
            field={@field}
            editor_form={@editor_form}
            stored={stored_value(@parent_assigns, field_name)}
            dataset={@dataset}
            scope_prefix={Map.get(@parent_assigns, :scope_prefix, "")}
            api_token_raw={Map.get(@parent_assigns, :api_token_raw, "")}
            link_types={Map.get(@parent_assigns, :editor_link_types) || []}
            doc_key={@doc_key}
            doc_type={@doc_type}
            document_rev={blocks_rev(@field, @editor_form, @document_rev, @parent_assigns)}
            form_gen={@form_gen}
            pick_gens={Map.get(@parent_assigns, :editor_pick_gens) || %{}}
            id_prefix={label_prefix}
            schema_admin={BarkparkWeb.Studio.Caps.admin_affordance?(Map.get(@parent_assigns, :caps))}
          />
        <% end %>
        <% end %>
      </.editor_field>
    <% end %>
    """
  end

  # The form takes another editor's save at once, and `editor_doc` stays this
  # tab's own row: read there, the blocks that save added were not found.
  defp stored_value(parent_assigns, name) do
    case BarkparkWeb.Studio.StudioLive.Handlers.Lifecycle.seen_doc(parent_assigns) do
      %{content: %{} = content} -> Map.get(content, name)
      _ -> nil
    end
  end

  # The newest revision this tab has heard of, another editor's save too, as a rejoin
  # draws it (bp-rejoin-words.js). Never one from after a post of the page that has no
  # answer yet: this process answers it before it reads of a later save.
  defp seen_rev(parent_assigns, editor_doc) do
    seen = BarkparkWeb.Studio.StudioLive.Handlers.Lifecycle.seen_doc(parent_assigns)
    Map.get(seen || editor_doc, :rev)
  end

  # The version a block field's canvas is given is the one its blocks are in: that of the
  # page's own row, or of the newest row it has heard of. Blocks that are in neither get
  # none, so the first write from them is a conflict.
  defp blocks_rev(%{"editor" => "blocks", "name" => name}, form, rev, %{editor_doc: _} = assigns)
       when is_binary(rev) do
    shown = Map.get(form, name)
    seen = BarkparkWeb.Studio.StudioLive.Handlers.Lifecycle.seen_doc(assigns)

    Enum.find_value([assigns.editor_doc, seen], "no-version", fn
      %{content: content, rev: rev} when is_binary(rev) ->
        if same_blocks?((content || %{})[name], shown), do: rev

      _ ->
        nil
    end)
  end

  defp blocks_rev(_field, _form, rev, _assigns), do: rev

  # Plain text is given a new block id each time it is read as blocks, so the stored
  # values are compared first.
  defp same_blocks?(stored, shown),
    do:
      stored == shown or
        Barkpark.Content.field_blocks(stored) == Barkpark.Content.field_blocks(shown)

  # [classic-body-is-blocks] task-310e40394d3b83da. A document that carries a
  # top-level `content["blocks"]` list (every post Studio creates from a layout
  # schema, and any document once opened in Beta) keeps its body in FREE
  # blocks, and `Content.Forms.classic_save_content` re-projects
  # `content["body"]` from those blocks on every Classic save — on purpose, so
  # a Classic save never clobbers Beta-authored blocks. A Classic `body` input
  # on such a document therefore accepted typing and threw it away: the draft
  # saved with an empty body. Show what is true instead, and a way to edit it.
  defp classic_body_in_blocks?(%{"name" => "body"}, parent_assigns) when is_map(parent_assigns) do
    case Map.get(parent_assigns, :editor_doc) do
      %{content: %{"blocks" => blocks}} when is_list(blocks) -> Enum.all?(blocks, &is_map/1)
      _ -> false
    end
  end

  defp classic_body_in_blocks?(_field, _parent_assigns), do: false

  # A read-only, TEXT-only preview of the projected body (tags stripped, never
  # injected as HTML), so the author still sees what the blocks say.
  defp classic_body_preview(parent_assigns) do
    html =
      case Map.get(parent_assigns, :editor_doc) do
        %{content: %{"body" => %{"html" => html}}} when is_binary(html) -> html
        _ -> ""
      end

    html
    |> String.replace(~r/<(br|\/p|\/h[1-6]|\/li|\/div)[^>]*>/i, "\n")
    |> String.replace(~r/<[^>]*>/, "")
    |> String.replace(["&lt;", "&gt;", "&quot;", "&#39;", "&nbsp;"], fn
      "&lt;" -> "<"
      "&gt;" -> ">"
      "&quot;" -> "\""
      "&#39;" -> "'"
      "&nbsp;" -> " "
    end)
    |> String.replace("&amp;", "&")
    |> String.replace(~r/\n{3,}/, "\n\n")
    |> String.trim()
    |> String.slice(0, 600)
  end

  # v2 structural field types own their own title via <fieldset><legend>.
  # Routing them through `editor_field` would render the same title twice
  # — once in `<label class="editor-field-label">`, once in the legend.
  # See `barkpark-jwcb`.
  defp self_titled?(type), do: type in ~w(arrayOf composite localizedText)

  # Whether a `readOnly` field renders display-only here: a non-admin viewer,
  # the same rule FieldInputs and the server's mutate door apply (#21536).
  # A field locked by its condition is display-only for an admin too.
  defp read_only_display?(%{"readOnly" => true, "lockedByRule" => true}, _parent_assigns),
    do: true

  defp read_only_display?(%{"readOnly" => true}, parent_assigns),
    do: not BarkparkWeb.Studio.Caps.admin_affordance?(Map.get(parent_assigns, :caps))

  defp read_only_display?(_field, _parent_assigns), do: false

  @doc """
  StudioLive editor column, extracted from StudioLive's former
  monolithic render; its live call site is now `studio_live_shell/1`.
  Renders the `<.document_header>` (Task #9) + form-with-fields when an
  `editor_doc` is loaded, or `<.empty_editor>` (Task #9) otherwise.
  Schema fields delegate to `<.studio_field_renderer>` (which itself
  wraps `FieldInputs.input/1` per Task #10 byte-identity contract).

  The TODO in `studio_live_shell/1` (hand-rolled editor column)
  is preserved verbatim — WI2 does NOT absorb that debt; it requires a
  `<.pane_column>` API change (design plan archived).

  Historical note: the plugin BookView / BookEditor LVs (removed in
  Goal `barkpark-zdy`) deliberately did NOT consume this component —
  their action sets diverged enough (Bokbasen pills, ONIX export,
  custom tab nav) that wrapping forced endless slots. They called
  `<.document_header>` directly. StudioLive is the only consumer today.

  Events bubble to StudioLive: save, autosave, show-history, delete-doc,
  publish, unpublish. The image and reference fields are owned
  client-side by `<bp-media-picker>` / `<bp-reference-picker>` (Task #12)
  and bridge through autosave.

  Slots:
    * `:extra_actions` — (optional) appended after Publish/Unpublish.
                          Currently unused; documented for plugin LVs.
    * `:empty_state`   — (optional) overrides the default
                          `<.empty_editor message="Select a document …">`.
  """
  attr :editor_doc, :map, default: nil
  attr :editor_schema, :map, default: nil
  attr :editor_type, :string, default: nil
  attr :editor_form, :map, required: true
  attr :editor_is_draft, :boolean, default: false
  attr :dataset, :string, required: true
  attr :validation_errors, :map, default: %{}
  attr :validation_warnings, :map, default: %{}
  attr :save_status, :string, default: ""

  # ── Concurrent-edit conflict (studio-concurrent-edit) ──────────────
  # True when a remote save of the open doc arrived while the local form
  # buffer held unsaved edits. Renders a "reload?" banner above the form
  # instead of silently overwriting the buffer; the button posts
  # "reload-remote-doc", which reloads the doc from the DB.
  attr :doc_conflict, :boolean, default: false
  attr :editor_form_gen, :integer, default: 0

  # ── Server-owned save halt mirror (p-hollow-studio-mirror) ─────────
  # The verbatim reason string from a `{:error, {:halted, reason}}` write
  # veto (a plugin lifecycle gate — M1 template violation today, the
  # hollow-doc quality gate tomorrow). `nil` → banner not rendered. The
  # editor MIRRORS this server truth; it never authors the copy or owns
  # the gate (charter D5/D6).
  attr :paper_halt, :string, default: nil
  attr :presences, :list, default: []
  attr :parent_assigns, :map, default: %{}
  attr :nav_group, :string, default: nil

  # ── Document views (Gyldendal parity E10) ──────────────────────────
  # `nav_view` is the open view's id, nil for the field form. `nav_view_docs`
  # are the related documents that view resolved. A schema that declares no
  # `desk.views` renders neither the tab row nor the list, byte-identical to
  # before.
  attr :nav_view, :string, default: nil
  attr :nav_view_docs, :list, default: []
  # True when the view's list holds more rows than its page shows.
  attr :nav_view_more, :boolean, default: false
  # The views a declared desk list gives this document; nil = the schema's.
  attr :editor_views, :list, default: nil
  attr :scope_prefix, :string, default: ""

  # ── Cross-field validations (Task barkpark-cgn) ────────────────────
  # List of unsatisfied rule maps (string-keyed: name, title, level,
  # fields). Empty list → banner not rendered, no visual cost on
  # schemas that declare no rules.
  attr :cross_violations, :list, default: []
  # ── Content preview side-pane (Goal barkpark-G1, task s3) ──────────
  # Doc-type-agnostic. Parent passes pre-rendered iodata + a soft
  # toggle. The pane is rendered iff `content_preview_rendered != nil`
  # AND the toggle is on — there is NO hardcoded doc-type gate.
  attr :content_preview_rendered, :any, default: nil
  attr :content_preview_visible, :boolean, default: true

  # ── Draft-vs-Published diff view (Task barkpark-uix) ───────────────
  # `diff_visible` flips the editor body between the form and the
  # field-level diff. `published_doc` is the published twin of the open
  # draft (nil when no draft is open, or when the draft has no
  # published counterpart). The toggle button is gated on both
  # editor_is_draft AND a non-nil published_doc — i.e. exactly the
  # case where a meaningful diff exists.
  attr :diff_visible, :boolean, default: false
  attr :published_doc, :map, default: nil

  # ── Editor-header doc actions (Goal barkpark-cjs, s4) ──────────────────
  # List of resolved doc-action maps from
  # `StudioLive.resolved_doc_actions/1`. Each entry is a string-keyed map
  # matching the `Barkpark.Plugin.doc_action` typespec — `"name"`,
  # `"label"`, `"kind"` (`"event"` | `"modal"` | `"link"`), `"scope"`
  # (`"editor_header"` | `"overflow"`), and an `"opts"` map carrying
  # per-kind payload (the phx-click event for `"event"`, an href template
  # for `"link"`, a modal payload for `"modal"`). When empty (e.g. legacy
  # callers that haven't been migrated yet), the editor header renders no
  # action buttons — the action bar should be considered authoritative.
  attr :doc_actions, :list, default: []

  # spd-bl-focus-after-select — threaded through to document_header above.
  attr :focus_on_mount, :boolean, default: false

  # THE ADMIN-TIER AFFORDANCE ANSWER, THREADED IN — NEVER RE-DERIVED HERE
  # (task-ea341f86571c5981). `Caps.admin_affordance?/1` at the StudioLive call
  # site reads the already-derived `:caps` assign; this component only consults
  # the boolean. Default FALSE fails closed: a caller that forgets to thread it
  # hides the admin-tier doc actions rather than advertising them.
  attr :admin?, :boolean, default: false

  slot :extra_actions
  slot :empty_state

  def studio_editor_shell(assigns) do
    show_diff_toggle =
      assigns.editor_doc != nil and assigns.editor_is_draft and
        assigns.published_doc != nil

    assigns =
      assigns
      |> assign(
        :show_content_preview,
        assigns.content_preview_rendered != nil and assigns.content_preview_visible and
          not (assigns.diff_visible and show_diff_toggle)
      )
      |> assign(:show_diff_toggle, show_diff_toggle)
      |> assign(:show_diff, show_diff_toggle and assigns.diff_visible)
      |> assign_tab_groups()

    ~H"""
    <%= if @editor_doc do %>
      <%!-- The open document is the page's main region (task-8e2fa7915ed7faa0);
            the paper and beta shells carry their own <main> instead. --%>
      <div class="editor-panel" data-role="content" role="main">
        <.document_header
          dataset={@dataset}
          title={doc_heading(@editor_doc, @editor_schema, @parent_assigns)}
          focus_on_mount={@focus_on_mount}
        >
          <:status_pill>
            <span class={"badge badge-#{if @editor_is_draft, do: "draft", else: @editor_doc.status}"}>
              <%= BarkparkWeb.StudioComponents.Panes.status_word(if @editor_is_draft, do: "draft", else: @editor_doc.status) %>
            </span>
          </:status_pill>
          <:presence>
            <% doc_presences = presences_on_doc(@presences, Barkpark.Content.published_id(@editor_doc.doc_id), @dataset) %>
            <%= if doc_presences != [] do %>
              <%!-- spd-b35: the indicator is DECORATION — it has no click
                    handler and `cursor: default`, so it must never be a
                    pointer target. `.presence-dots` is `pointer-events: none`
                    in root.html.heex; the per-dot `title=` tooltip that used
                    to carry the editor's name went with it. It was mouse-only
                    anyway (a 10px hover target, invisible to keyboard and
                    touch), so the name now rides `role="img"` +
                    `aria-label` on the group, which every input mode can
                    reach. The richer hover/inspection affordance still lives
                    on `.presence-nav` in the studio bar (`.presence-tooltip`),
                    which this change does not touch. --%>
              <div class="presence-dots" role="img" aria-label={presence_dots_label(doc_presences)}>
                <%= for p <- doc_presences do %>
                  <div class="presence-dot" style={"background: #{p.color}"}></div>
                <% end %>
              </div>
            <% end %>
          </:presence>
          <:actions>
            <%!-- task-43fe1756e8ae8120: `extra_actions` (the Classic/Beta mode
                  toggle and its identity alert) render OUTSIDE the overflow
                  menu. The menu collapses its rightmost children into a
                  popover of CLONES that forward the click to the original
                  child; the toggle is a two-button GROUP, so its clone forwards
                  to the group div and neither mode fires. At phone width the
                  toggle was always the first child collapsed. --%>
            <%= render_slot(@extra_actions) %>
            <bp-overflow-menu class="bp-overflow-menu" data-label={gettext("More actions")}>
              <%= for action <- @doc_actions do %>
                <.doc_action_button
                  action={action}
                  editor_doc={@editor_doc}
                  dataset={@dataset}
                  admin?={@admin?}
                  workspace_slug={scope_slug(@parent_assigns, :current_workspace)}
                  project_slug={scope_slug(@parent_assigns, :current_project)}
                />
              <% end %>
            </bp-overflow-menu>
          </:actions>
        </.document_header>

        <div class={"editor-with-preview " <> if(@show_content_preview, do: "has-onix-preview", else: "")}>
        <div class="editor-body editor-panel-main">
          <%= if @editor_schema && desk?(@parent_assigns) do %>
            <%!-- The desk draws the type's name and the title over the form,
                  as the TanStack Studio does (`Desk.DocStyle`). --%>
            <div class="editor-meta dk-form-head">
              <div class="dk-kind">{@editor_schema.title}</div>
              <div class="dk-big-title">{doc_heading(@editor_doc, @editor_schema, @parent_assigns)}</div>
            </div>
          <% end %>
          <%= if @editor_schema && !desk?(@parent_assigns) do %>
            <div class="editor-meta">
              <%!-- A schema's `:icon` is workspace DATA and nullable, so it gets
                    the same `drawable_icon/1` guard `tab_icon/1` and
                    `doc_action_glyph/1` already use. Unguarded, an iconless
                    schema 500'd the WHOLE Studio editor for every document of
                    that type — the largest of the three spd-w18-nil-icon-500
                    crash sites. --%>
              <.icon name={drawable_icon(@editor_schema.icon) || "file"} size={14} /> <%= @editor_schema.title %> &middot; <%= ngettext("1 field", "%{count} fields", length(@editor_schema.fields)) %>
            </div>
          <% end %>

          <.cross_violations_banner violations={@cross_violations} />
          <%!-- An always-drawn slot (no box of its own): a banner that came
                and went changed the children here, and morphdom moved the
                fields below to put it in, which blurred the editor and ended
                an IME composition (#28349 r3 review, K6). --%>
          <div id="doc-conflict-slot" style="display: contents;">
            <.doc_conflict_banner
              id={"doc-conflict-" <> Barkpark.Content.published_id(@editor_doc.doc_id)}
              conflict={@doc_conflict}
              disabled={BarkparkWeb.Studio.Desk.ReadonlyFields.refused?("reload-remote-doc", @parent_assigns)}
              theirs={for({name, texts} <- @parent_assigns[:editor_rt_clash] || %{}, not match?({:lost, _}, name), text <- texts, do: text)}
              lost={for({{:lost, _}, texts} <- @parent_assigns[:editor_rt_clash] || %{}, text <- texts, do: text)}
              paused={paused_titles(@editor_schema, @parent_assigns[:editor_text_paused])}
            />
          </div>
          <div id="told-slot" style="display: contents;">
            <.told_banner
              lines={BarkparkWeb.Studio.StudioLive.RefusedSave.told_lines(@parent_assigns)}
              doc={BarkparkWeb.Studio.StudioLive.PostIdentity.value(@dataset, @editor_doc.type, @editor_doc.doc_id)}
            />
          </div>
          <.paper_halt_banner reason={@paper_halt} />

          <%= if @show_diff do %>
            <BarkparkWeb.Components.DraftDiff.draft_diff
              draft={@editor_doc}
              published={@published_doc}
              schema={@editor_schema}
              ref_title={diff_ref_title(@dataset, @parent_assigns)}
            />
          <% else %>
            <%!-- DOCUMENT VIEWS (Gyldendal parity E10). Sanity's
                  `defaultDocumentNode` puts tabs beside «Felt» that list OTHER
                  documents related to this one. The row renders only for a
                  schema that declares `desk.views`, and «Felt» is always the
                  first tab so the form is one click away. --%>
            <% doc_views = Views.views_for(@editor_schema, @editor_views) %>
            <div :if={doc_views != []} class="bp-view-bar" role="tablist" data-test-id="document-views">
              <button
                type="button"
                phx-click="select-view"
                phx-value-view=""
                role="tab"
                aria-selected={to_string(@nav_view == nil)}
                tabindex={if @nav_view == nil, do: "0", else: "-1"}
                class={"bp-view-tab " <> if(@nav_view == nil, do: "is-active", else: "")}
                data-test-id="document-view-form"
              ><%= gettext("Fields") %></button>
              <button
                :for={v <- doc_views}
                type="button"
                phx-click="select-view"
                phx-value-view={v["id"]}
                role="tab"
                aria-selected={to_string(@nav_view == v["id"])}
                tabindex={if @nav_view == v["id"], do: "0", else: "-1"}
                title={v["title"]}
                class={"bp-view-tab " <> if(@nav_view == v["id"], do: "is-active", else: "")}
                data-test-id="document-view-tab"
                data-view-id={v["id"]}
              ><%= v["title"] %></button>
            </div>

            <div :if={@nav_view != nil} class="bp-view-list" data-test-id="document-view-list">
              <p :if={@nav_view_docs == []} class="bp-pane-notice" role="status" data-test-id="document-view-empty">
                <%= gettext("No documents yet") %>
              </p>
              <%!-- The desk list's own row, linked by URL to the document. --%>
              <BarkparkWeb.StudioComponents.Panes.pane_doc_item
                :for={rel <- @nav_view_docs}
                id={"view-doc-#{rel.id}"}
                href={Paths.studio_path(@scope_prefix, [rel.type, rel.id], @dataset)}
                title={rel.title}
                doc_id={rel.id}
                status={rel[:status] || ""}
                is_draft={rel.is_draft}
                badge={rel[:badge]}
                meta={rel[:meta] || rel[:updated]}
                description={rel[:description]}
                media={rel[:media]}
                media_slot={rel[:media_slot] == true}
                type_icon={rel[:type_icon]}
              />
              <button
                :if={@nav_view_more}
                type="button"
                class="btn btn-ghost btn-sm"
                style="margin:8px 12px;"
                phx-click="view-more"
                data-test-id="document-view-more"
              ><%= gettext("Show more") %></button>
            </div>

            <%= if @nav_view == nil and schema_groups(@editor_schema) != [] do %>
              <%!-- A roving tabindex: only the selected group is a Tab stop, and
                    bp-tab-keys.js moves between groups on the arrow keys
                    (task-9bf415c3d78b42d6). The editor form is the panel. --%>
              <div class="bp-tab-bar" role="tablist">
                <%!-- The desk leads with All fields, as the TanStack Studio and
                      Sanity do: every field, grouped or not (nav_group nil).
                      While the groups wait (History open) it is the tab shown,
                      so it stays live and takes the focus; the rest wait
                      (DocumentPane.tsx `GroupTabs`). --%>
                <button
                  :if={desk?(@parent_assigns)}
                  type="button"
                  id="bp-group-tab-all-fields"
                  phx-click="select-group"
                  phx-value-group=""
                  role="tab"
                  aria-selected={to_string(is_nil(@nav_group))}
                  aria-controls="editor-tabpanel"
                  tabindex={if tab_stop(@editor_schema, @nav_group, @parent_assigns) == "all-fields", do: "0", else: "-1"}
                  class={"bp-tab " <> if(is_nil(@nav_group), do: "is-active", else: "")}
                ><span class="bp-tab-label"><%= gettext("All fields") %></span></button>
                <%= for grp <- @tab_groups do %>
                  <button
                    type="button"
                    id={"bp-group-tab-" <> grp["name"]}
                    disabled={desk_groups_waiting?(@parent_assigns)}
                    phx-click="select-group"
                    phx-value-group={grp["name"]}
                    role="tab"
                    aria-selected={to_string(@nav_group == grp["name"])}
                    aria-controls="editor-tabpanel"
                    tabindex={if tab_stop(@editor_schema, @nav_group, @parent_assigns) == grp["name"], do: "0", else: "-1"}
                    title={grp["title"]}
                    aria-label={grp["title"]}
                    class={"bp-tab " <> if(@nav_group == grp["name"], do: "is-active", else: "")}
                  ><span :if={tab_icon(grp) != "circle"} class="bp-tab-icon" aria-hidden="true"><.icon name={tab_icon(grp)} /></span><span class="bp-tab-label"><%= grp["title"] || grp["name"] %></span></button>
                <% end %>
              </div>
            <% end %>

            <%!-- phx-auto-recover="ignore" (Gyldendal friction 65/66): LiveView
                  1.1 re-posts EVERY id-bearing form[phx-change] on socket rejoin
                  (getFormsForRecovery filters only on the ignore attribute), so a
                  deploy restart, a laptop waking, or a network blip turned an
                  untouched editor into an "autosave" of the browser's whole form
                  — a draft with no keystroke, and before Forms.coerce_params a
                  corrupt one. Autosave already persists each change within its
                  500 ms debounce, so recovery has nothing to restore. --%>
            <%!-- The group tabs' panel is this wrapper, not the form: ARIA
                  does not allow role="tabpanel" on a <form> (axe
                  aria-allowed-role). --%>
            <%!-- Left out of the patch that opens another document, so no
                  input of the last one is kept (`DocSwap`). --%>
            <BarkparkWeb.Studio.Desk.ReadonlyFields.fields parent_assigns={@parent_assigns}>
            <div
              :if={@nav_view == nil and not BarkparkWeb.Studio.StudioLive.DocSwap.swapping?(@parent_assigns)}
              id="editor-tabpanel"
              role={if schema_groups(@editor_schema) != [], do: "tabpanel"}
              aria-labelledby={if schema_groups(@editor_schema) != [], do: "bp-group-tab-" <> tab_stop(@editor_schema, @nav_group, @parent_assigns)}
            >
            <%!-- `data-studio-held`: what Studio asks before a link leaves or
                  the tab closes while a field is held (bp-studio-leave.js,
                  task-c4b59891f88686e0). The desk asks from its pane
                  (`Desk.LeaveGuard`). Not drawn while nothing is held. --%>
            <form
              phx-submit="save"
              phx-change="autosave"
              phx-auto-recover="ignore"
              id="editor-form"
              data-bp-form-gen={@editor_form_gen}
              data-bp-row-mounts={BarkparkWeb.Studio.StudioLive.Handlers.RowMounts.attr(@parent_assigns)}
              data-bp-rt-ids={BarkparkWeb.Studio.StudioLive.Handlers.RowMounts.ids_attr(@parent_assigns)}
              data-bp-words={BarkparkWeb.Studio.StudioLive.RejoinWords.attr(@editor_schema)}
              data-bp-rev={seen_rev(@parent_assigns, @editor_doc)}
              data-desk-undo-keys={desk?(@parent_assigns) && BarkparkWeb.Studio.Desk.DocUndo.names(@editor_schema)}
              data-studio-held={not desk?(@parent_assigns) && BarkparkWeb.Studio.Desk.LeaveGuard.message(@parent_assigns)}
              phx-value-_bp_doc={BarkparkWeb.Studio.StudioLive.PostIdentity.value(@dataset, @editor_doc.type, @editor_doc.doc_id)}
              data-bp-too-large={gettext("Not saved: this document is too large for Studio to save. What you typed is still here. Copy it before you leave the page.")}
              data-bp-stale={gettext("Not saved: load the page again to go on writing. What you typed is still here. Copy it first.")}
              data-bp-stopped={gettext("The last press was not carried out. The Copy buttons only copy what is saved: select the text and copy it with the keyboard.")}
            >
              <%!-- Per field, the number of the last remote value this page
                    showed (bp-array-focus.js; `RemoteValues.seen_value/1`
                    when the form is drawn). --%>
              <input type="hidden" name="_bp_seen" id={"bp-seen-" <> Barkpark.Content.published_id(@editor_doc.doc_id)} value={BarkparkWeb.Studio.StudioLive.Handlers.RemoteValues.seen_value(@parent_assigns)} phx-update="ignore" />
              <%!-- The desk's one Field actions menu, opened by each field's button. --%>
              <BarkparkWeb.Studio.Desk.FieldActions.shared_menu :if={desk?(@parent_assigns)} />
              <%!-- The synthetic Title input backs the `title` column every
                    list row shows. A SINGLETON that declares no `title`
                    field (the twin's Forside — Sanity's `preview.prepare`
                    gives it a fixed name) has nothing for an author to type
                    there, so it renders no Title input and the header falls
                    back to the schema title instead (Gyldendal parity E1.5). --%>
              <%!-- A `title` field that declares a group shows on that
                    group's tab only, as Sanity draws it (task-515960f9b7e4f65a).
                    A title with no group keeps showing on every tab. --%>
              <.editor_field
                :if={title_input?(@editor_schema) and title_on_tab?(@editor_schema, @nav_group)}
                label={title_label(@editor_schema)}
                required={(get_title_validation(@editor_schema) || %{})["required"] == true}
                mark_hidden={desk?(@parent_assigns)}
                slots={desk?(@parent_assigns) && BarkparkWeb.Studio.Desk.FieldSlots.of(%{"name" => "title", "type" => "string"}, @parent_assigns)}
                errors={Map.get(@validation_errors, "title", [])}
                warnings={Map.get(@validation_warnings, "title", [])}
                for={field_id_prefix(@editor_doc.doc_id, @parent_assigns) <> "title"}
              >
                <input type="text" id={field_id_prefix(@editor_doc.doc_id, @parent_assigns) <> "title"} name="doc[title]" value={@editor_form["title"]} class="form-input" aria-required={(get_title_validation(@editor_schema) || %{})["required"] == true && "true"} phx-debounce="300" />
              </.editor_field>
              <%= if @editor_schema do %>
                <%!-- In the desk, fields that name a schema fieldset are drawn
                      inside it (`Desk.Fieldsets`); elsewhere every entry is a
                      lone field. --%>
                <%= for entry <- shown_entries(@editor_schema, @nav_group, @editor_form, @parent_assigns) do %>
                  <Fieldsets.entry :let={field} entry={entry} scope={@editor_doc.doc_id}>
                  <.studio_field_renderer
                    field={BarkparkWeb.Studio.Desk.FieldLock.resolve(field, BarkparkWeb.Studio.Desk.FieldLock.values(@editor_form, @editor_doc), desk?(@parent_assigns))}
                    editor_form={@editor_form}
                    dataset={@dataset}
                    validation_errors={@validation_errors}
                    validation_warnings={@validation_warnings}
                    parent_assigns={@parent_assigns}
                    doc_key={@editor_doc.doc_id}
                    doc_type={@editor_doc.type}
                    document_rev={@editor_doc.rev}
                    form_gen={@editor_form_gen}
                  />
                  </Fieldsets.entry>
                <% end %>
              <% end %>
              <div class="editor-actions">
                <span class="save-status" role="status" aria-live="polite"><%= BarkparkWeb.Studio.SaveStatus.label(@save_status) %></span>
                <%!-- Gyldendal parity E1.6 — the publish bar's warning count:
                      Sanity's warning-level validation nags here and never
                      blocks; the fields carry the wording inline. --%>
                <% warning_count = Barkpark.Content.Validation.leaf_count(@validation_warnings) %>
                <span
                  :if={warning_count > 0}
                  class="bp-validation-warnings"
                  role="status"
                  data-test-id="validation-warnings"
                ><%= ngettext("%{count} warning — publishing is still allowed", "%{count} warnings — publishing is still allowed", warning_count) %></span>
              </div>
              <%!-- Last child on purpose: the end mark of `PostIdentity`. --%>
              <input type="hidden" name={BarkparkWeb.Studio.StudioLive.PostIdentity.end_key()} value={BarkparkWeb.Studio.StudioLive.PostIdentity.value(@dataset, @editor_doc.type, @editor_doc.doc_id)} />
            </form>
            <%!-- The desk's one comment composer, outside the form: its text is no field's. --%>
            <BarkparkWeb.Studio.Desk.FieldComments.composer :if={desk?(@parent_assigns) and BarkparkWeb.Studio.Desk.FieldComments.post_allowed?(@parent_assigns)} identity={BarkparkWeb.Studio.StudioLive.PostIdentity.value(@dataset, @editor_doc.type, @editor_doc.doc_id)} />
            </div>
            </BarkparkWeb.Studio.Desk.ReadonlyFields.fields>
          <% end %>
        </div>
        <BarkparkWeb.Components.ContentPreview.content_preview
          :if={@show_content_preview}
          rendered={@content_preview_rendered}
          type={@editor_type || ""}
        />
        </div>
      </div>
    <% else %>
      <%= if @empty_state != [] do %>
        <%= render_slot(@empty_state) %>
      <% else %>
        <.empty_editor message="Select a document to edit">
          <:icon><.icon name="file-text" size={40} /></:icon>
        </.empty_editor>
      <% end %>
    <% end %>
    """
  end

  # Dataset arm mirrors PresenceState.on_doc/3 (tsk-url-p0): the same doc_id
  # in another dataset is NOT co-presence.
  defp presences_on_doc(presences, doc_id, dataset) do
    Enum.filter(presences, &(&1.doc_id == doc_id and Map.get(&1, :dataset) == dataset))
  end

  # spd-b35: the accessible name for the `.presence-dots` group. Replaces the
  # per-dot `title=` tooltip, which only a mouse could reach and which the
  # group's `pointer-events: none` now makes unreachable even by one. Same
  # "<name> is editing" vocabulary the tooltip used, folded into one sentence
  # so a screen reader announces the group once instead of per 10px dot.
  defp presence_dots_label(presences) do
    names = Enum.map(presences, &Map.get(&1, :name, "User"))

    case names do
      [one] -> gettext("%{name} is editing", name: one)
      many -> gettext("%{names} are editing", names: Enum.join(many, ", "))
    end
  end

  # Slug off the parent LV's resolved scope structs — "" when unscoped
  # (flat surface) so href interpolation degrades to empty segments.
  defp scope_slug(parent_assigns, key) do
    case Map.get(parent_assigns || %{}, key) do
      %{slug: slug} when is_binary(slug) -> slug
      _ -> ""
    end
  end

  @doc """
  Renders a single editor-header doc-action — `"event"`, `"modal"`, or
  `"link"` — from a resolved doc-action map (see
  `Barkpark.Plugin.doc_action` typespec + `StudioLive.default_doc_actions/2`).

  Used by `studio_editor_shell/1` to walk the resolved list inside
  `<bp-overflow-menu>`. Splits out so the case statement stays out of the
  shell's main HEEx.

    * `"event"` → `<button phx-click=<opts.event>>`
    * `"modal"` → `<button phx-click="schema_action" phx-value-name=<name>>`
      — rendered ONLY when `@admin?`, because `schema_action` is `:admin`-tier
      in `BarkparkWeb.Studio.Caps.classify/1`
    * `"link"`  → `<a href=<interpolated-href>>`

  Class / style / `data-test-id` are read off `opts` so the host's built-in
  buttons preserve their existing attrs (`btn btn-primary btn-sm` on
  Publish, `color: var(--destructive)` on Delete, `data-test-id` on
  Duplicate / Open another / schema actions). Plugin-contributed actions
  without those opts fall back to `btn btn-ghost btn-sm`.
  """
  attr :action, :map, required: true
  attr :editor_doc, :map, default: nil
  attr :dataset, :string, required: true
  # Scope slugs for href interpolation (tsk-url-p2): a schema action may
  # carry :workspace / :project placeholders alongside :dataset / :id.
  attr :workspace_slug, :string, default: ""
  attr :project_slug, :string, default: ""
  # See `studio_editor_shell/1`'s note: the `"modal"` kind dispatches
  # `schema_action`, which `Caps.classify/1` rules :admin-tier, so it renders
  # only for an admin seat. `"event"` and `"link"` actions are unaffected.
  attr :admin?, :boolean, default: false

  def doc_action_button(assigns) do
    ~H"""
    <%= case @action["kind"] do %>
      <% "link" -> %>
        <a
          href={
            interpolate_doc_action_href(
              @action,
              @editor_doc,
              @dataset,
              @workspace_slug,
              @project_slug
            )
          }
          class={action_button_class(@action)}
          title={@action["label"]}
          aria-label={@action["label"]}
          target={action_link_opt(@action, "target")}
          rel={action_link_opt(@action, "rel")}
          data-test-id={doc_action_test_id(@action)}
        ><.doc_action_glyph action={@action} /></a>
      <% "modal" -> %>
        <button
          :if={@admin?}
          type="button"
          class={action_button_class(@action)}
          style={action_button_style(@action)}
          title={@action["label"]}
          aria-label={@action["label"]}
          data-test-id={doc_action_test_id(@action)}
          phx-click="schema_action"
          phx-value-name={@action["name"]}
        ><.doc_action_glyph action={@action} /></button>
      <% _ -> %>
        <%!-- default: "event" — dispatch the named phx-click event. Publish
              and Unpublish carry different ids (`lifecycle_dom_id/1`). --%>
        <button
          type="button"
          id={lifecycle_dom_id(@action)}
          class={action_button_class(@action)}
          style={action_button_style(@action)}
          title={@action["label"]}
          aria-label={@action["label"]}
          data-test-id={doc_action_test_id(@action)}
          phx-click={doc_action_event(@action)}
        ><.doc_action_glyph action={@action} /></button>
    <% end %>
    """
  end

  # Renders the action's icon if one is declared, falling back to the
  # text label so plugin-contributed actions that pre-date the icon
  # convention still render a clickable button. The icon SVG is
  # aria-hidden so screen readers announce the parent button's
  # aria-label exactly once. See task barkpark-jl4x.
  attr :action, :map, required: true

  defp doc_action_glyph(assigns) do
    icon_name = doc_action_icon(assigns.action)
    assigns = assign(assigns, :icon_name, drawable_icon(icon_name))

    ~H"""
    <%= if @icon_name do %>
      <span class="bp-action-icon" aria-hidden="true"><.icon name={@icon_name} size={16} /></span>
    <% else %>
      <%= @action["label"] %>
    <% end %>
    """
  end

  # Read the icon name from either `opts.icon` (task barkpark-jl4x
  # convention for built-ins) or the top-level `"icon"` key (existing
  # schema-action spec — see `Barkpark.Plugin.doc_action` typespec and
  # `OnixEdit.document_actions/0`). Returns nil when neither is set;
  # callers fall back to the text label so the button stays usable.
  defp doc_action_icon(action) do
    case action do
      %{"opts" => %{"icon" => icon}} when is_binary(icon) -> icon
      %{"icon" => icon} when is_binary(icon) -> icon
      _ -> nil
    end
  end

  # A doc action's icon can arrive from a PLUGIN or a workspace SCHEMA, so the
  # name is an unbounded string from outside the tree — `known_icon?/1` is the
  # guard `BarkparkWeb.Icons` prescribes for exactly that case. An unknown name
  # degrades to `nil`, which is the shape `doc_action_glyph/1` already handles
  # by rendering the action's text label: a readable button rather than either
  # a wrong picture or (in :test, where `icon/1` raises) a crashed render.
  # Developer-authored names stay honest — the icons tripwire reds on those
  # statically, before they can ever reach this fallback.
  #
  # Kept clear of any `attr` declaration: `attr` binds to the NEXT function
  # defined, so a private helper sitting between `attr :action` and
  # `doc_action_glyph/1` gets compiled as the component itself and is then
  # called with an assigns map.
  defp drawable_icon(name) when is_binary(name) do
    if BarkparkWeb.Icons.known_icon?(name), do: name, else: nil
  end

  defp drawable_icon(_), do: nil

  defp doc_action_event(action) do
    case action["opts"] do
      %{"event" => ev} when is_binary(ev) -> ev
      _ -> action["name"]
    end
  end

  defp action_button_class(action) do
    case action["opts"] do
      %{"class" => c} when is_binary(c) -> c
      _ -> "btn btn-ghost btn-sm"
    end
  end

  # `target` / `rel` for `"link"` actions. Absent from `opts` → nil → the
  # attribute is not emitted at all, so every link action that predates this
  # (OnixEdit's Export ONIX) keeps rendering byte-identically. The Preview
  # action sets `_blank` + `noopener`: it navigates to a DIFFERENT origin (the
  # consumer site), and doing that in the Studio's own tab would kill the
  # LiveView the editor is running in.
  defp action_link_opt(action, key) do
    case action["opts"] do
      %{^key => v} when is_binary(v) and v != "" -> v
      _ -> nil
    end
  end

  defp action_button_style(action) do
    case action["opts"] do
      %{"style" => s} when is_binary(s) -> s
      _ -> nil
    end
  end

  # task-964a7fb95408ca3f: Publish and Unpublish sit at the same place in the
  # header. With no id, the patch after a publish morphed the one <button> in
  # place, the focus stayed on it, and a second Enter unpublished. Different
  # ids make LiveView's patch swap the element, so the focus leaves with the
  # pressed button. Only these two: one of them is on the page at a time.
  defp lifecycle_dom_id(%{"name" => name}) when name in ["publish", "unpublish"],
    do: "doc-action-" <> name

  defp lifecycle_dom_id(_action), do: nil

  defp doc_action_test_id(action) do
    case action["opts"] do
      %{"data_test_id" => id} when is_binary(id) ->
        id

      _ ->
        case action["kind"] do
          k when k in ["modal", "link"] -> "schema-action-#{action["name"]}"
          _ -> nil
        end
    end
  end

  # Same interpolation StudioLive used for schema-declared `"link"`
  # actions. Falls back to `"#"` when href is missing. Substitutes
  # `:dataset` and `:id` (published id — drafts. prefix stripped).
  defp interpolate_doc_action_href(action, doc, dataset, ws_slug, proj_slug) do
    case action["opts"] do
      %{"href" => href} when is_binary(href) ->
        do_interpolate_href(href, doc, dataset, ws_slug, proj_slug)

      _ ->
        case action["href"] do
          href when is_binary(href) -> do_interpolate_href(href, doc, dataset, ws_slug, proj_slug)
          _ -> "#"
        end
    end
  end

  # Placeholder vocabulary: :dataset · :id · :workspace · :project · :slug
  # (tsk-url-p2 added the scope pair — a plugin action can address the
  # scoped API, e.g. href: "/w/:workspace/p/:project/v1/data/doc/:dataset/...").
  # :workspace is replaced before :w-anything ambiguity can arise because
  # the replacements run longest-token-first.
  # Delegates to `Barkpark.Content.PreviewLocations.interpolate/5` — the ONE
  # placeholder-substitution implementation, shared with the batch backlinks
  # -> locations resolver (task-c5d5e045e7efcc96). Same vocabulary, same
  # longest-token-first order; `studio_preview_link_action_test.exs` pins
  # that a StudioLive-rendered href and a direct `interpolate/5` call agree
  # for the same inputs.
  defp do_interpolate_href(href, doc, dataset, ws_slug, proj_slug) do
    Barkpark.Content.PreviewLocations.interpolate(href, doc, dataset, ws_slug, proj_slug)
  end

  @doc """
  Renders the cross-field validation banner at the top of the editor pane
  (Task barkpark-cgn). Empty list → nothing renders. Each violation
  surfaces its title and level (error|warning) plus the first involved
  field as a hint.

  This is the first-pass UI from the task spec — count + per-rule rows.
  The inline-per-field highlight pass lives behind future work, gated on
  stable per-field DOM ids (currently absent from `editor_field`).
  """
  attr :violations, :list, default: []

  def cross_violations_banner(assigns) do
    assigns =
      assign(
        assigns,
        :counts,
        %{
          error: Enum.count(assigns.violations, &(&1["level"] == "error")),
          warning: Enum.count(assigns.violations, &(&1["level"] == "warning"))
        }
      )

    ~H"""
    <%= if @violations != [] do %>
      <div class="bp-violations" role="status" aria-live="polite" data-test-id="cross-violations">
        <div class="bp-violations-summary">
          <span class="bp-violations-count">
            <%= ngettext("1 issue:", "%{count} issues:", length(@violations)) %>
          </span>
          <%= if @counts.error > 0 do %>
            <span class="bp-violations-error"><%= ngettext("1 error", "%{count} errors", @counts.error) %></span>
          <% end %>
          <%= if @counts.error > 0 and @counts.warning > 0 do %>
            <span>·</span>
          <% end %>
          <%= if @counts.warning > 0 do %>
            <span class="bp-violations-warning"><%= ngettext("1 warning", "%{count} warnings", @counts.warning) %></span>
          <% end %>
        </div>
        <ul class="bp-violations-list">
          <%= for v <- @violations do %>
            <li class={"bp-violation-item bp-violations-#{v["level"] || "error"}"}
                data-test-id={"cross-violation-#{v["name"]}"}>
              <span class="bp-violation-title"><%= Barkpark.Content.CrossValidator.label(v) %></span>
              <%= if is_list(v["fields"]) and v["fields"] != [] do %>
                <span class="bp-violation-fields">&nbsp;— <%= List.first(v["fields"]) %></span>
              <% end %>
            </li>
          <% end %>
        </ul>
      </div>
    <% end %>
    """
  end

  attr :lines, :list, required: true, doc: "`RefusedSave.told_lines/1`"
  attr :doc, :string, default: nil

  # Changes made while the connection was down that are not saved: at the top too,
  # as the field they were in may be on another tab, or its row gone.
  defp told_banner(assigns) do
    ~H"""
    <div :if={@lines != []} class="bp-violations" role="alert" data-test-id="told-banner">
      <div class="bp-violations-summary">
        <span class="bp-violations-warning">
          {gettext("Not everything you changed while the connection was down is saved.")}
        </span>
      </div>
      <p :for={line <- @lines}>{line}</p>
      <button type="button" class="btn btn-sm" phx-click="autosave" phx-value-_bp_doc={@doc} phx-value-_bp_told="[]">
        {gettext("Close")}
      </button>
    </div>
    """
  end

  @doc """
  Concurrent-edit conflict banner (studio-concurrent-edit). Rendered above the
  form when another user saved the open document while the local buffer held
  unsaved edits. Offers a Reload action ("reload-remote-doc") that discards the
  buffer and reloads from the DB. `conflict == false` → nothing renders.
  Theirs' blocks past five fold under an "N more" line, still in the page
  (task-66200f2c6a01ab57): no block of theirs is hidden, and a whole clash
  does not draw a banner taller than the form.
  """
  attr :conflict, :boolean, default: false

  attr :id, :string,
    default: "doc-conflict",
    doc: "per document, so two panes draw no id twice; the fold is `<id>-more`"

  attr :disabled, :boolean,
    default: false,
    doc:
      "a read-only view (`Desk.ReadonlyFields`): Reload is refused there, so it is drawn disabled"

  attr :theirs, :list,
    default: [],
    doc:
      "the words of each rich text block another editor rewrote where this one's text is held (`RichTextRemote`), as TanStack's clash card shows theirs"

  attr :paused, :list,
    default: [],
    doc:
      "the titles of the fields whose autosave a rejoin hold paused until a Save or Reload (`TextRejoin.hold/3`)"

  attr :lost, :list,
    default: [],
    doc:
      "A's words in a row another editor moved or removed, which the save had no row for (`RichTextRemote.DroppedRows`)"

  def doc_conflict_banner(assigns) do
    ~H"""
    <%= if @conflict do %>
      <div class="bp-violations bp-doc-conflict" role="alert" aria-live="assertive"
           data-test-id="doc-conflict-banner">
        <div class="bp-violations-summary">
          <span class="bp-violations-warning">
            <%= gettext("Updated by another user — your unsaved edits are kept.") %>
          </span>
        </div>
        <p :if={@paused != []} class="bp-doc-conflict-paused" data-test-id="doc-conflict-paused">
          <%= gettext("Autosave is paused for %{fields} until you Save or Reload.",
            fields: Enum.join(@paused, ", ")
          ) %>
        </p>
        <p :if={@lost != []} class="bp-doc-conflict-lost" data-test-id="doc-conflict-lost">
          <%= gettext("Your text was in a row another editor moved or removed. Copy it before you reload.") %>
        </p>
        <blockquote :for={text <- @lost} class="bp-doc-conflict-theirs" data-version="mine">{text}</blockquote>
        <blockquote :for={text <- Enum.take(@theirs, 5)} class="bp-doc-conflict-theirs" data-version="theirs">{text}</blockquote>
        <%!-- A patch would close the fold under the reader: `open` is the page's (#28891 review). --%>
        <details
          :if={length(@theirs) > 5}
          id={@id <> "-more"}
          class="bp-doc-conflict-more"
          data-test-id="doc-conflict-more"
          phx-mounted={JS.ignore_attributes(["open"])}
        >
          <summary><%= gettext("%{count} more", count: length(@theirs) - 5) %></summary>
          <blockquote :for={text <- Enum.drop(@theirs, 5)} class="bp-doc-conflict-theirs" data-version="theirs">{text}</blockquote>
        </details>
        <button
          type="button"
          class="btn btn-sm"
          phx-click="reload-remote-doc"
          disabled={@disabled}
          data-test-id="doc-conflict-reload"
        ><%= gettext("Reload") %></button>
      </div>
    <% end %>
    """
  end

  @doc """
  Server-owned save-halt mirror (p-hollow-studio-mirror). Rendered when a
  paper write was vetoed by a plugin lifecycle gate — the write seam returns
  `{:error, {:halted, reason}}` and the paper handler stashes `reason` in the
  `paper_halt` assign. The banner shows that server reason VERBATIM (M1
  template violation today, the hollow-doc quality gate tomorrow): the editor
  mirrors the server truth and never authors its own copy (charter D5/D6).
  `reason == nil` → nothing renders; the next accepted edit clears the assign.
  """
  attr :reason, :string, default: nil

  def paper_halt_banner(assigns) do
    ~H"""
    <%= if @reason do %>
      <div class="bp-violations bp-paper-halt" role="alert" aria-live="assertive"
           data-test-id="paper-halt-banner">
        <div class="bp-violations-summary">
          <span class="bp-violations-error"><%= @reason %></span>
        </div>
      </div>
    <% end %>
    """
  end

  # Gyldendal parity E1.5 — see the Title input comment in the shell.
  # Public for the desk's loading frame (`Desk.DocFrame`), which draws the
  # same Title row before the editor lands.
  @doc false
  def title_input?(nil), do: true

  # Gyldendal parity E1.8: a type with no `title` field renders no synthetic
  # Title input when something else backs the list rows — a singleton (the
  # header shows the schema title) OR a `list_preview.title` field (the title
  # column is derived from it on write). A titleless type with neither keeps
  # the input: it is the only thing that can name its rows.
  def title_input?(schema) do
    has_title_field = not is_nil(Barkpark.Content.TitleDerivation.title_field(schema))

    has_title_field or
      not (singleton?(schema) or
             is_binary(Barkpark.Content.TitleDerivation.preview_title_field(schema)))
  end

  # The synthetic Title input follows the `title` field's `group` the way
  # `visible_fields/2` filters every other field (task-515960f9b7e4f65a). The
  # input stays when no tab is selected, when the schema has no title field,
  # and when the title field declares no group. Sanity also accepts a list of
  # groups, so a list matches any of its names.
  @doc false
  def title_on_tab?(_schema, nil), do: true

  def title_on_tab?(schema, nav_group) when is_binary(nav_group) do
    case Barkpark.Content.TitleDerivation.title_field(schema) do
      %{"group" => group} when is_binary(group) and group != "" -> group == nav_group
      %{"group" => [_ | _] = groups} -> nav_group in groups
      _ -> true
    end
  end

  def title_on_tab?(_schema, _nav_group), do: true

  # The document's heading (the sr-only h1 and the desk's big title): the
  # page's title (`Shared.assign_page_title/2`), which names the newest stored
  # row this tab has seen, or this tab's own held title
  # (task-42a6f063263338f6). `editor_doc` stays this tab's own row after
  # another editor's save, so naming it kept the old title. A published or
  # revision view draws another row in `editor_doc` (`PublishedView`,
  # `RevisionView`), and that row is the one to name.
  defp doc_heading(doc, schema, parent) do
    other_row? =
      BarkparkWeb.Studio.Desk.PublishedView.active?(parent) or
        BarkparkWeb.Studio.Desk.RevisionView.shown?(parent)

    case parent[:page_title] do
      title when is_binary(title) and not other_row? and is_map_key(parent, :editor_doc) ->
        title

      _ ->
        BarkparkWeb.Studio.DocTitle.shown(doc.title) || preview_title(doc, schema) ||
          singleton_title(schema) || gettext("Untitled")
    end
  end

  defp preview_title(doc, schema),
    do: Barkpark.Content.TitleDerivation.preview_title(doc, schema)

  # Gyldendal parity E7 follow-up: the synthetic Title input backs the
  # schema's OWN `title` field when there is one, so it wears that field's
  # declared title («Tittel»), not a hard-coded «Title». A schema with no title
  # field (or none loaded) keeps the localised chrome word.
  @doc false
  def title_label(schema) do
    case schema && Barkpark.Content.TitleDerivation.title_field(schema) do
      %{"title" => t} when is_binary(t) and t != "" -> t
      _ -> gettext("Title")
    end
  end

  defp singleton_title(schema) do
    if schema && singleton?(schema) && title_input?(schema) == false, do: schema.title, else: nil
  end

  defp singleton?(schema), do: Map.get(schema, :singleton) == true

  defp field_description(%{"description" => d}) when is_binary(d) and d != "", do: d
  defp field_description(_), do: nil

  defp get_title_validation(nil), do: nil

  defp get_title_validation(schema) do
    case Enum.find(schema.fields, &(&1["name"] == "title")) do
      # Error-level rules only: a warning-level `required` nags, it does not
      # paint the asterisk (Gyldendal parity E1.6).
      %{"validation" => v} -> Barkpark.Content.Validation.rules_at(v, :error)
      _ -> nil
    end
  end

  @doc """
  Read the `groups` declaration from a schema map (Sanity-style field-group
  tabs). Tolerates atom or string keys; returns `[]` for legacy schemas that
  never declared any groups so the editor's tab bar is hidden entirely
  (back-compat invariant — post/page/author/etc. render unchanged).
  """
  def schema_groups(nil), do: []

  def schema_groups(schema) do
    case Map.get(schema, :groups) || Map.get(schema, "groups") do
      list when is_list(list) -> list
      _ -> []
    end
  end

  # The tabs to draw. The desk draws a group's tab only while one of its
  # fields shows, and falls back to All fields when the chosen group's tab is
  # gone (`Desk.FieldGroups`). The old Studio draws every declared group.
  defp assign_tab_groups(%{editor_schema: schema, parent_assigns: parent} = assigns) do
    if desk?(parent) do
      form = assigns[:editor_form]

      assigns
      |> assign(:tab_groups, FieldGroups.shown(schema, form))
      |> assign(:nav_group, FieldGroups.current(schema, assigns[:nav_group], form))
    else
      assign(assigns, :tab_groups, schema_groups(schema))
    end
  end

  # The group tab that is the bar's one Tab stop: the selected group, else the
  # first, so the bar is never unreachable from the keyboard. On the desk,
  # no group selected is All fields (its tab's id ends "all-fields").
  defp tab_stop(schema, nav_group, parent_assigns) do
    names = Enum.map(schema_groups(schema), & &1["name"])

    cond do
      nav_group in names -> nav_group
      desk?(parent_assigns) -> "all-fields"
      true -> List.first(names)
    end
  end

  # Per-group icon (task barkpark-sfzn). Plugins that omit "icon" still
  # render — falls back to a neutral "circle" so the tab bar never blanks.
  # A group's icon is workspace-schema data, so an unrecognised name gets the
  # same neutral "circle" rather than reaching `icon/1`, which raises in :test.
  defp tab_icon(%{"icon" => icon}) when is_binary(icon) and icon != "",
    do: drawable_icon(icon) || "circle"

  defp tab_icon(_), do: "circle"

  # The banner names each paused field by its title (`TextRejoin.hold/3`).
  defp paused_titles(schema, [_ | _] = keys) do
    fields = (is_map(schema) && Map.get(schema, :fields)) || []

    Enum.map(keys, fn key ->
      case Enum.find(fields, &(is_map(&1) and &1["name"] == key)) do
        %{"title" => title} when is_binary(title) and title != "" -> title
        _ -> key
      end
    end)
  end

  defp paused_titles(_schema, _keys), do: []

  # The fields the form draws, in order: on the chosen tab and not hidden by
  # `visibleWhen`, gathered into the schema's fieldsets in the desk.
  defp shown_entries(schema, nav_group, form, parent_assigns) do
    schema.fields
    |> Enum.reject(&(&1["name"] == "title"))
    |> visible_fields(nav_group)
    |> Enum.filter(&Visibility.visible?(&1, form))
    |> Fieldsets.entries(Fieldsets.of(schema, desk?(parent_assigns)))
  end

  @doc """
  Filter top-level fields to those visible on the currently selected tab.

  `nav_group == nil` — no active tab → show everything (legacy / no-groups
  schemas, plus the back-compat path while StudioLive is mounting).

  `nav_group` set — keep only fields whose `"group"` attribute matches the
  active tab. Fields without a `"group"` are not surfaced on any tab; the
  ONIX book schema tags every top-level field explicitly so this is a
  deliberate signal, not an oversight (decision recorded in this task).
  """
  def visible_fields(fields, nil), do: fields

  def visible_fields(fields, group_name) when is_binary(group_name) do
    Enum.filter(fields, &FieldGroups.in_group?(&1, group_name))
  end

  # A top-level field's own findings out of a `Validation.check_tree/3` half:
  # a leaf is a plain list; a composite / array node keeps its own under
  # `:__self__` and its subfields' under their names (rendered by the
  # component, never joined into the top-level line).
  # An image field's declared subfields (Sanity's `alt`) have no inputs of
  # their own in the form, the picker edits them, so their findings show under
  # the image field, named by the subfield's title (task-6f2b84a0e32688ad).
  defp image_subfield_findings(%{"type" => "image"} = field, %{} = tree) do
    titles =
      Map.new(List.wrap(field["fields"]), fn f -> {f["name"], f["title"] || f["name"]} end)

    for {name, messages} <- tree, is_binary(name), is_list(messages), msg <- messages do
      "#{Map.get(titles, name, name)}: #{msg}"
    end
  end

  defp image_subfield_findings(_field, _tree), do: []

  defp own_findings(list) when is_list(list), do: list
  defp own_findings(%{__self__: list}) when is_list(list), do: list
  defp own_findings(_), do: []

  # The Diff view's reference resolver (task-30d564b8b1219ab9): the referenced
  # document's title, read in the editor's own tenant scope — the same
  # `scope_opts_from_assigns/1` seam the paper sidebar uses for its relations.
  defp diff_ref_title(dataset, parent_assigns) do
    scope = BarkparkWeb.ScopeHelpers.scope_opts_from_assigns(parent_assigns)
    fn id, ref_type -> Barkpark.Content.reference_title(id, ref_type, dataset, scope) end
  end
end
