defmodule BarkparkWeb.Components.Fields.ArrayRefRow do
  @moduledoc """
  A row of an array of references in the desk's form, as the TanStack Studio
  draws it (`RefArrayInput.tsx`, `SortableRows.tsx`, J09): the drag handle,
  the target, and the item's "…" menu (Remove, Copy, Duplicate, Add item
  before and Add item after).

  Only the desk draws a row this way (`ArrayField` hands a reference row
  here when the array has a desk path, `id_base`); the old Studio keeps its
  picker and row buttons.

  THE TARGET. A filled row is a link named by its target's title, with the
  type's tile and the type under it; it opens the target in the pane after
  this one (`parentRefPath` is the item's path, `categories[_key=="c1"]`).
  There the target takes the editor, and this document is drawn read-only
  (`PaneComponent`), its reference lit as the one open. The titles are the
  desk's (`Desk.ItemRefs`, read for the viewer), never the browser's:

    * a target no document holds, or one outside the viewer's scope, is not
      a link: it says "Document unavailable" and shows the stored id;
    * a target whose title the viewer may not read is named by its id and
      says its title is hidden (`Refs.targets/3`, `hidden`);
    * a target not read yet shows its id until the read lands.

  An empty row is labelled "Reference to <types>", as Sanity's, over the
  reference search (`bp-reference-picker`); Add item and the two adds open
  it with the search focused (`desk:item-open`, `bp-desk-array-menu.js`).

  THE SAME POST AS BEFORE. The row posts its value through the same hidden
  input the picker's row posted, `doc[categories][0]` holding the stored
  id (`FieldInputs.reference_id/1`), so the save reads it as it always has
  and a stored row, keyed, weak or a bare id, comes back as it was
  (`Content.Forms`). The handle and the menu are the object item's own
  (`ArrayItemDialog.handle/1`, `ArrayItemMenu`), so every move and menu
  press is the same `array_op` press, with the document's mark. Duplicate
  is disabled for a target the field's `to` does not allow, or one that
  cannot be read, and the server refuses such a copy too.
  """
  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  alias BarkparkWeb.Components.Fields.{ArrayItemDialog, ArrayItemMenu}
  alias BarkparkWeb.Studio.StudioLive.PostedReferences

  attr :stem, :string, required: true, doc: ~s(the item's path, `categories[_key=="c1"]`)
  attr :idx, :integer, required: true
  attr :key, :string, default: nil, doc: "the row's `_key`"
  attr :count, :integer, required: true, doc: "how many items the array has"
  attr :field, :string, required: true
  attr :path, :string, required: true, doc: "the array's input path, `doc[categories]`"
  attr :input_name, :string, required: true, doc: "the row's input, `doc[categories][0]`"
  attr :value, :string, required: true, doc: "the stored id, \"\" for an empty row"
  attr :mark, :string, default: nil, doc: "which row the input is for (`PostedReferences`)"

  attr :target, :map,
    default: nil,
    doc: "the desk's read of the target (`Refs.targets/3`), nil while unread"

  attr :link, :string, default: nil, doc: "the path that opens the target, nil for none"
  attr :types, :list, default: [], doc: "the types the reference may point at"
  attr :search, :any, default: nil, doc: "the reference search, for an empty row"
  attr :readonly, :boolean, default: false

  attr :read_doc, :boolean,
    default: false,
    doc: "a read-only document's (#26963): the item's menu offers Copy only"

  attr :on_reorder, :string, default: "array_op"
  attr :phx_target, :any, default: nil
  attr :help_id, :string, required: true, doc: "the array's keyboard help, for the handle"
  attr :errors, :list, default: []
  attr :warnings, :list, default: []

  @doc "One reference row: handle, target and menu."
  def row(assigns) do
    # `ArrayField` calls this with a plain map, as it calls its own rows.
    assigns =
      assigns
      |> Map.put_new(:__changed__, nil)
      |> Map.put_new(:read_doc, false)
      |> Map.put_new(:mark, nil)
      |> Map.put(:state, state(assigns.value, assigns[:target]))

    ~H"""
    <li
      class="bp-array-row dk-array-row dk-ref-array-row"
      data-row-index={@idx}
      data-row-key={@key}
      data-item-path={@stem}
      data-ref-state={@state}
    >
      <ArrayItemDialog.handle
        idx={@idx}
        key={@key}
        count={@count}
        field={@field}
        path={@path}
        readonly={@readonly}
        on_reorder={@on_reorder}
        help_id={@help_id}
      />
      <div :if={@state == "empty"} class="dk-ref-search">
        <div class="dk-ref-label">{gettext("Reference to %{types}", types: types_text(@types))}</div>
        {@search}
      </div>
      <div :if={@state != "empty"} class="dk-ref-value" id={@stem} tabindex="-1">
        <input :if={@mark} type="hidden" name={PostedReferences.mark_name()} value={@mark} />
        <input type="hidden" name={@input_name} value={@value} />
        <.target_link
          :if={@state in ["found", "hidden"] and @link}
          link={@link}
          state={@state}
          target={@target}
          value={@value}
        />
        <.target_text
          :if={@state not in ["found", "hidden"] or !@link}
          state={@state}
          target={@target}
          value={@value}
        />
      </div>
      <ArrayItemMenu.menu
        stem={@stem}
        field={@field}
        path={@path}
        index={@idx}
        key={@key}
        readonly={@readonly or @read_doc}
        on_reorder={@on_reorder}
        target={@phx_target}
        opens_copy={false}
        duplicable={duplicable?(@state, @target, @types)}
      />
      <span :for={err <- @errors} class="error" data-error-for-row={@idx}>{err}</span>
      <span :for={warn <- @warnings} class="warning" role="note" data-warning-for-row={@idx}>{warn}</span>
    </li>
    """
  end

  attr :link, :string, required: true
  attr :state, :string, required: true
  attr :target, :map, default: nil
  attr :value, :string, required: true

  # A target the viewer can open: a link LiveView patches to.
  defp target_link(assigns) do
    ~H"""
    <.link patch={@link} class="dk-item-preview dk-ref-link" data-desk-ref>
      <.preview state={@state} target={@target} value={@value} />
    </.link>
    """
  end

  attr :state, :string, required: true
  attr :target, :map, default: nil
  attr :value, :string, required: true

  # A target with nothing to open (gone, out of reach, not read yet), or a
  # row outside a desk pane: the same preview, not a link.
  defp target_text(assigns) do
    ~H"""
    <div class="dk-item-preview dk-ref-text">
      <.preview state={@state} target={@target} value={@value} />
    </div>
    """
  end

  attr :state, :string, required: true
  attr :target, :map, default: nil
  attr :value, :string, required: true

  defp preview(%{state: "found"} = assigns) do
    ~H"""
    <span class="media" aria-hidden="true">
      <BarkparkWeb.Icons.desk_icon name={@target[:icon] || "document"} size={21} />
    </span>
    <span class="text">
      <span class="title">{@target.title}</span>
      <span :if={@target[:type_title]} class="subtitle">{@target.type_title}</span>
    </span>
    """
  end

  defp preview(%{state: "hidden"} = assigns) do
    ~H"""
    <span class="media" aria-hidden="true">
      <BarkparkWeb.Icons.desk_icon name="eye-closed" size={21} />
    </span>
    <span class="text">
      <code class="title dk-ref-id">{@value}</code>
      <span class="subtitle">{gettext("Title hidden")}</span>
    </span>
    """
  end

  defp preview(%{state: "missing"} = assigns) do
    ~H"""
    <span class="media" aria-hidden="true">
      <BarkparkWeb.Icons.desk_icon name="help-circle" size={21} />
    </span>
    <span class="text">
      <span class="title">{gettext("Document unavailable")}</span>
      <code class="subtitle dk-ref-id">{@value}</code>
    </span>
    """
  end

  defp preview(assigns) do
    ~H"""
    <span class="media" aria-hidden="true">
      <BarkparkWeb.Icons.desk_icon name="document" size={21} />
    </span>
    <span class="text">
      <code class="title dk-ref-id">{@value}</code>
    </span>
    """
  end

  # What the row shows: an empty row's search; a target read and there, by
  # title; one whose title is hidden from the viewer, or one no document the
  # viewer can read holds, by id; one not read yet, by id.
  defp state("", _target), do: "empty"
  defp state(_value, nil), do: "pending"
  defp state(_value, %{type: type}) when not is_binary(type), do: "missing"
  defp state(_value, %{hidden: true}), do: "hidden"
  defp state(_value, _target), do: "found"

  # Duplicate is offered for a target of a type the field's `to` allows (any,
  # when it names none), and for one not read yet: the server checks the
  # copy again (`Handlers.ArrayItems`). A target that cannot be read is not
  # copied.
  defp duplicable?("missing", _target, _types), do: false
  defp duplicable?(_state, %{type: type}, [_ | _] = types) when is_binary(type), do: type in types
  defp duplicable?(_state, _target, _types), do: true

  defp types_text([]), do: gettext("a document")
  defp types_text(types), do: Enum.join(types, gettext(" or "))
end
