defmodule BarkparkWeb.Components.Fields.ArrayItemMenu do
  @moduledoc """
  An array item's "…" menu in the desk's form, as the TanStack Studio's
  (`SortableRows.tsx` `ItemMenu`): Remove, Copy, Duplicate, Add item before
  and Add item after.

  The button is named "Item actions" and its id is the item's path with
  `-menuButton`, `links[_key=="l1"]-menuButton`, as Sanity's Studio names
  it. The menu is an HTML popover of the desk's menu look (`Desk.Menu`):
  Enter or a click opens it, Escape or a click outside closes it.
  `bp-desk-array-menu.js` places it by its button, keeps `aria-expanded`,
  focuses the first item and moves the focus with the arrow keys. A patch
  leaves those attributes alone.

  WHAT EACH ITEM SENDS. Remove, Duplicate and the two adds are the list's
  own `array_op` presses, with the same `field`, `path` and `index` as the
  old row buttons, so they carry the document's mark (`PostIdentity`) and
  are written by `Handlers.Fields.array_op/2` (`Handlers.ArrayItems` for
  the new ones). `open` asks the server to open the new item's dialog (a
  string row's input takes the caret instead; a string's Duplicate opens
  nothing, `opens_copy`).

  A TYPED ARRAY (`types`, `ArrayField.member_typing/1`, #26961): with two
  or more item types, Add item before and Add item after open a menu of the
  types, nested in the item's menu, as the array's Add item does
  (`add_menu/1`); the type chosen sends the same `insert_row` with its
  `kind`, so the new item is of that type, at that place, and opens. With
  one type there is nothing to choose: the add stays a direct press and
  sends that type's `kind`.

  Copy writes nothing: it sends `desk-item-copy`, naming the item by its
  `_key` too (a peer's insert above it moves its index), and the server answers
  with the item as a clipboard item, as a field's Copy field is answered
  (`Desk.FieldActions`). The menu carries what `bp-desk-field-actions.js`
  reads for that (`data-desk-field`, `data-desk-copy-failed`), and the item
  carries `data-desk-field-copy`, so the clipboard write starts in the click
  as it does for a field.

  A READ-ONLY DOCUMENT (`readonly`, or the desk's published version, an old
  revision or a viewer, `Desk.ReadonlyFields`) keeps the menu with Copy only:
  a read stays reachable, and no write is drawn. Those fields sit in a
  disabled fieldset, where no button can be pressed, so the "…" there is a
  `role="button"` span and Copy a `role="menuitem"` div; `bp-desk-array-menu.js`
  opens and closes that menu (`data-desk-item-menu-opener`).
  """
  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  alias BarkparkWeb.Studio.Desk.Menu
  alias Phoenix.LiveView.JS

  attr :stem, :string, required: true, doc: ~s(the item's path, `links[_key=="l1"]`)
  attr :field, :string, required: true, doc: "the array field's name"
  attr :path, :string, required: true, doc: "the array's input path, `doc[links]`"
  attr :index, :integer, required: true

  attr :key, :string,
    default: nil,
    doc:
      "the row's `_key`: Remove, Duplicate and the two adds name the row by it (task-76af545f9570d19e, task-5511cbc0ab5e6011)"

  attr :readonly, :boolean, default: false
  attr :on_reorder, :string, default: "array_op"
  attr :target, :any, default: nil

  attr :duplicable, :boolean,
    default: true,
    doc: "whether Duplicate is offered: not for a target outside `to` (`ArrayRefRow`)"

  attr :opens_copy, :boolean,
    default: true,
    doc: "whether Duplicate opens the copy (an object item's dialog); a string's copy does not"

  attr :types, :list,
    default: nil,
    doc:
      "`%{value, title}` of each item type of a typed array (`ArrayField.member_typing/1`): the two adds then ask for the type (#26961)"

  @doc "The item's \"…\" button and its menu."
  def menu(assigns) do
    assigns =
      assign(assigns,
        button_id: assigns.stem <> "-menuButton",
        menu_id: assigns.stem <> "-menu"
      )

    ~H"""
    <.read_menu
      :if={@readonly}
      button_id={@button_id}
      menu_id={@menu_id}
      field={@field}
      path={@path}
      index={@index}
      key={@key}
    />
    <div :if={!@readonly} class="dk-item-actions">
      <button
        type="button"
        id={@button_id}
        class="icon-btn dk-item-menu-button"
        popovertarget={@menu_id}
        aria-haspopup="menu"
        aria-expanded="false"
        aria-label={gettext("Item actions")}
        data-tip={gettext("Show more")}
        data-tip-side="right"
        phx-mounted={JS.ignore_attributes(["aria-expanded", "style"])}
      ><BarkparkWeb.Icons.desk_icon name="ellipsis-horizontal" size={21} /></button>
      <div
        id={@menu_id}
        popover
        role="menu"
        aria-labelledby={@button_id}
        class="dk-item-menu dk-menu"
        data-desk-item-menu
        data-desk-field={@field}
        data-desk-copy-failed={gettext("Could not copy to the clipboard")}
        data-desk-unavailable={gettext("Copy and paste did not load. Reload the page.")}
      >
        <Menu.item
          role="menuitem"
          tabindex="-1"
          icon="trash"
          danger
          popovertarget={@menu_id}
          popovertargetaction="hide"
          phx-click={@on_reorder}
          phx-target={@target}
          phx-value-action="remove_row"
          phx-value-field={@field}
          phx-value-path={@path}
          phx-value-index={@index}
          phx-value-key={@key}
          data-desk-item-action="remove"
        >{gettext("Remove")}</Menu.item>
        <Menu.item
          role="menuitem"
          tabindex="-1"
          icon="copy"
          popovertarget={@menu_id}
          popovertargetaction="hide"
          phx-click="desk-item-copy"
          phx-value-path={@path}
          phx-value-index={@index}
          phx-value-key={@key}
          data-desk-field-copy
          data-desk-item-action="copy"
        >{gettext("Copy")}</Menu.item>
        <Menu.item
          role="menuitem"
          tabindex="-1"
          icon="add-document"
          popovertarget={@menu_id}
          popovertargetaction="hide"
          phx-click={@on_reorder}
          phx-target={@target}
          phx-value-action="duplicate_row"
          phx-value-field={@field}
          phx-value-path={@path}
          phx-value-index={@index}
          phx-value-key={@key}
          phx-value-open={@opens_copy && "item"}
          disabled={!@duplicable}
          data-desk-item-action="duplicate"
        >{gettext("Duplicate")}</Menu.item>
        <.add
          :for={{at, place} <- [{@index, "before"}, {@index + 1, "after"}]}
          stem={@stem}
          menu_id={@menu_id}
          place={place}
          types={@types}
          field={@field}
          path={@path}
          index={at}
          key={@key}
          on_reorder={@on_reorder}
          target={@target}
        />
      </div>
    </div>
    """
  end

  attr :stem, :string, required: true
  attr :menu_id, :string, required: true
  attr :place, :string, required: true, doc: ~s("before" or "after")
  attr :types, :list, default: nil
  attr :field, :string, required: true
  attr :path, :string, required: true
  attr :index, :integer, required: true, doc: "where the new item goes"
  attr :key, :string, default: nil
  attr :on_reorder, :string, required: true
  attr :target, :any, default: nil

  # Add item before or after. In a typed array of two or more types
  # (#26961) it opens a menu of the types, as the array's own Add item does,
  # and the item added is of the type chosen; a type's press closes both
  # menus. Otherwise it adds an item at once: of the one type, if the array
  # has one (`kind`), or an empty item.
  defp add(assigns) do
    {kind, submenu} =
      case assigns.types do
        [%{value: value}] -> {value, false}
        [_, _ | _] -> {nil, true}
        _ -> {nil, false}
      end

    assigns =
      assign(assigns,
        kind: kind,
        submenu: submenu,
        opener_id: "#{assigns.stem}-add-#{assigns.place}",
        types_id: "#{assigns.stem}-add-#{assigns.place}-menu",
        icon: if(assigns.place == "before", do: "insert-above", else: "insert-below"),
        label:
          if(assigns.place == "before",
            do: gettext("Add item before"),
            else: gettext("Add item after")
          )
      )

    ~H"""
    <Menu.item
      :if={!@submenu}
      role="menuitem"
      tabindex="-1"
      icon={@icon}
      popovertarget={@menu_id}
      popovertargetaction="hide"
      phx-click={@on_reorder}
      phx-target={@target}
      phx-value-action="insert_row"
      phx-value-field={@field}
      phx-value-path={@path}
      phx-value-index={@index}
      phx-value-key={@key}
      phx-value-place={@place == "after" && "after"}
      phx-value-kind={@kind}
      phx-value-open="item"
      data-desk-item-action={"add-" <> @place}
    >{@label}</Menu.item>
    <Menu.item
      :if={@submenu}
      id={@opener_id}
      role="menuitem"
      tabindex="-1"
      icon={@icon}
      popovertarget={@types_id}
      aria-haspopup="menu"
      aria-expanded="false"
      phx-mounted={JS.ignore_attributes(["aria-expanded", "style"])}
      data-desk-item-action={"add-" <> @place}
    >{@label}</Menu.item>
    <div
      :if={@submenu}
      id={@types_id}
      popover
      role="menu"
      aria-labelledby={@opener_id}
      class="dk-item-menu dk-menu"
      data-desk-item-menu
      data-desk-item-submenu
    >
      <Menu.item
        :for={type <- @types}
        role="menuitem"
        tabindex="-1"
        popovertarget={@menu_id}
        popovertargetaction="hide"
        phx-click={@on_reorder}
        phx-target={@target}
        phx-value-action="insert_row"
        phx-value-field={@field}
        phx-value-path={@path}
        phx-value-index={@index}
        phx-value-key={@key}
        phx-value-place={@place == "after" && "after"}
        phx-value-kind={type.value}
        phx-value-open="item"
        data-desk-item-action={"add-" <> @place <> "-type"}
      >{type.title}</Menu.item>
    </div>
    """
  end

  attr :button_id, :string, required: true
  attr :menu_id, :string, required: true
  attr :field, :string, required: true
  attr :path, :string, required: true
  attr :index, :integer, required: true
  attr :key, :string, default: nil

  # A read-only document's menu: Copy only, drawn of elements a disabled
  # fieldset leaves pressable (`bp-desk-array-menu.js` opens it).
  defp read_menu(assigns) do
    ~H"""
    <div class="dk-item-actions">
      <span
        role="button"
        tabindex="0"
        id={@button_id}
        class="icon-btn dk-item-menu-button"
        aria-haspopup="menu"
        aria-expanded="false"
        aria-controls={@menu_id}
        aria-label={gettext("Item actions")}
        data-tip={gettext("Show more")}
        data-tip-side="right"
        data-desk-item-menu-opener={@menu_id}
        phx-mounted={JS.ignore_attributes(["aria-expanded", "style"])}
      ><BarkparkWeb.Icons.desk_icon name="ellipsis-horizontal" size={21} /></span>
      <div
        id={@menu_id}
        popover
        role="menu"
        aria-labelledby={@button_id}
        class="dk-item-menu dk-menu"
        data-desk-item-menu
        data-desk-field={@field}
        data-desk-copy-failed={gettext("Could not copy to the clipboard")}
        data-desk-unavailable={gettext("Copy and paste did not load. Reload the page.")}
      >
        <div
          role="menuitem"
          tabindex="-1"
          class="dk-menu-item"
          phx-click="desk-item-copy"
          phx-value-path={@path}
          phx-value-index={@index}
          phx-value-key={@key}
          data-desk-field-copy
          data-desk-item-action="copy"
        >{gettext("Copy")}<span class="dk-menu-icon" aria-hidden="true"><BarkparkWeb.Icons.desk_icon name="copy" size={21} /></span></div>
      </div>
    </div>
    """
  end

  attr :id, :string, required: true, doc: "the button's id"
  attr :types, :list, required: true, doc: "`%{value, title}` of each item type"
  attr :field, :string, required: true
  attr :path, :string, required: true
  attr :count, :integer, required: true, doc: "how many items the array has"
  attr :readonly, :boolean, default: false
  attr :on_reorder, :string, default: "array_op"
  attr :target, :any, default: nil

  @doc """
  "Add item" of an array whose items are of several types
  (`ArrayField.member_typing/1`): a menu of the types, as Sanity's insert
  menu. The item added is of the type chosen, at the end, and opens.
  """
  def add_menu(assigns) do
    assigns = assign(assigns, :menu_id, assigns.id <> "-menu")

    ~H"""
    <div class="dk-add-item">
      <button
        type="button"
        id={@id}
        class="bp-array-btn bp-array-btn-add"
        popovertarget={@menu_id}
        aria-haspopup="menu"
        aria-expanded="false"
        disabled={@readonly}
        phx-mounted={JS.ignore_attributes(["aria-expanded", "style"])}
      ><span aria-hidden="true">+ </span>{gettext("Add item")}</button>
      <div
        id={@menu_id}
        popover
        role="menu"
        aria-labelledby={@id}
        class="dk-item-menu dk-menu"
        data-desk-item-menu
      >
        <Menu.item
          :for={type <- @types}
          role="menuitem"
          tabindex="-1"
          popovertarget={@menu_id}
          popovertargetaction="hide"
          phx-click={@on_reorder}
          phx-target={@target}
          phx-value-action="insert_row"
          phx-value-field={@field}
          phx-value-path={@path}
          phx-value-index={@count}
          phx-value-kind={type.value}
          phx-value-open="item"
        >{type.title}</Menu.item>
      </div>
    </div>
    """
  end
end
