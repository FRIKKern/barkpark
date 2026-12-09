defmodule BarkparkWeb.Studio.Desk.NavDrawer do
  @moduledoc """
  The desk navbar's drawer, as the TanStack Studio's (`Navbar.tsx`
  `NavDrawer`, Sanity's phone navbar, J46): below 900 px the tools and the
  user menu give way in the bar, and "Open menu" before the logo opens a
  drawer from the left with who you are, the tools, Help and resources, the
  appearance and Sign out.

  The drawer is a modal `<dialog>` named "Menu": Tab stays inside, Escape or
  "Close menu" shuts it and the focus goes back to "Open menu", and picking
  a tool closes it. `bp-desk-navbar.js` opens and closes it, keeps
  `aria-expanded` on the button, and switches the appearance as the user
  menu's radios do (here they are pressed buttons, as TanStack's).

  The tools are `Desk.Navbar`'s, the same list in the same order, each with
  `aria-current` on the page's own. Help and resources closes the drawer and
  opens the navbar's own help menu (`Desk.HelpMenu`), so there is one of
  it. Who you are is `UserMenu.me/1`. Network shares, a Barkpark tool the
  bar has for a shares admin, gives way on a phone and is here too.

  Live patches refresh the tool links. The browser keeps the dialog open
  and owns the expanded and appearance state.

  While the Tasks plugin is on, the drawer's foot starts with Tasks, the
  button that opens the desk's Tasks sidebar (`Desk.TasksPanel`), as
  TanStack's: a phone's bar has no room for it.

  "Your profile", before Sign out, opens the presence profile (the display
  name and colour other people see), as the bar's own presence pill does
  (`show-profile`). Under 600 px that pill gives way, as TanStack's phone
  bar draws no avatar of yours, so on a phone this is the way in
  (task-ec46e037f7a4c0c8).
  """
  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  alias BarkparkWeb.Studio.Desk.Navbar
  alias BarkparkWeb.Studio.Desk.UserMenu
  alias Phoenix.LiveView.JS

  attr :dataset, :string, required: true
  attr :desk_base, :string, required: true
  attr :desk_mode, :atom, required: true
  attr :scope_prefix, :string, default: ""
  attr :current_path, :string, default: nil
  attr :admin?, :boolean, default: false
  attr :ops?, :boolean, default: true

  attr :shares?, :boolean,
    default: false,
    doc: "the bar's Network shares, which gives way on a phone"

  attr :tasks?, :boolean,
    default: false,
    doc: "the Tasks sidebar's button, while the Tasks plugin is on"

  attr :current_user, :any, default: nil
  attr :api_token, :any, default: nil
  attr :workspace, :any, default: nil

  attr :desk_uri, :string,
    default: nil,
    doc: "the page's URL: the desk's tools keep its perspective"

  @doc "The menu button and its drawer."
  def drawer(assigns) do
    workspace_id = assigns.workspace && assigns.workspace.id
    {main, more} = Navbar.split(Map.put(assigns, :workspace_id, workspace_id))

    assigns =
      assign(assigns,
        tools: main ++ more,
        me: UserMenu.me(assigns),
        signed_in?: assigns.current_user != nil or assigns.api_token != nil
      )

    ~H"""
    <div class="dk nav-drawer-wrap" id="dk-drawer-wrap">
      <button
        id="dk-drawer-open"
        type="button"
        class="icon-btn nav-drawer-btn"
        aria-label={gettext("Open menu")}
        data-tip={gettext("Open menu")}
        aria-haspopup="dialog"
        aria-expanded="false"
        phx-mounted={JS.ignore_attributes("aria-expanded")}
        aria-controls="dk-drawer"
        data-desk-drawer-open
      >
        <BarkparkWeb.Icons.desk_icon name="menu" size={21} />
      </button>
      <dialog id="dk-drawer" class="nav-drawer" aria-label={gettext("Menu")} phx-mounted={JS.ignore_attributes("open")}>
        <header>
          <span :if={@me} class="avatar" aria-hidden="true">{UserMenu.initials(@me.name)}</span>
          <span :if={!@me} class="logo" aria-hidden="true">B</span>
          <span class="drawer-who">{if @me, do: @me.name, else: "Barkpark Studio"}</span>
          <button type="button" class="icon-btn" aria-label={gettext("Close menu")} data-desk-drawer-close>
            <BarkparkWeb.Icons.desk_icon name="close" size={21} />
          </button>
        </header>
        <nav class="drawer-tools" aria-label={gettext("Tools")}>
          <%= for tool <- @tools do %>
            <span
              :if={tool.disabled}
              class="drawer-item"
              role="link"
              aria-disabled="true"
              title={"#{tool.label} — #{tool.reason}"}
            >{tool.label}</span>
            <a
              :if={!tool.disabled}
              href={tool.href}
              class={["drawer-item", tool.active && "on"]}
              aria-current={tool.active && "page"}
              data-desk-drawer-pick
            >{tool.label}</a>
          <% end %>
        </nav>
        <div class="drawer-foot">
          <BarkparkWeb.Studio.Desk.TasksPanel.drawer_item :if={@tasks?} />
          <button :if={@shares?} type="button" class="drawer-item drawer-shares" phx-click="shares-open" data-desk-drawer-pick>
            <span class="menu-icon-text">
              <BarkparkWeb.Icons.desk_icon name="share-2" size={21} />{gettext("Network shares")}
            </span>
          </button>
          <button type="button" class="drawer-item" data-desk-drawer-help>
            <span class="menu-icon-text">
              <BarkparkWeb.Icons.desk_icon name="help-circle" size={21} />{gettext("Help and resources")}
            </span>
          </button>
          <hr />
          <button
            :for={{value, label, icon} <- appearances()}
            type="button"
            class="drawer-item check"
            aria-pressed="false"
            phx-mounted={JS.ignore_attributes("aria-pressed")}
            aria-label={appearance_name(value)}
            data-desk-appearance={value}
          >
            <span class="menu-icon-text"><BarkparkWeb.Icons.desk_icon name={icon} size={21} />{label}</span>
          </button>
          <hr />
          <button type="button" class="drawer-item" phx-click="show-profile" data-desk-drawer-pick>
            <span class="menu-icon-text">
              <BarkparkWeb.Icons.desk_icon name="user" size={21} />{gettext("Your profile")}
            </span>
          </button>
          <%= if @signed_in? do %>
            <.form :let={_f} for={%{}} as={:session} action="/logout" method="post" class="drawer-signout">
              <button type="submit" class="drawer-item">
                <span class="menu-icon-text">{gettext("Sign out")}<BarkparkWeb.Icons.desk_icon name="leave" size={21} /></span>
              </button>
            </.form>
          <% end %>
        </div>
      </dialog>
    </div>
    """
  end

  defp appearances do
    [
      {"system", gettext("System"), "desktop"},
      {"dark", gettext("Dark"), "moon"},
      {"light", gettext("Light"), "sun"}
    ]
  end

  defp appearance_name("system"), do: gettext("Use system appearance")
  defp appearance_name("dark"), do: gettext("Use dark appearance")
  defp appearance_name("light"), do: gettext("Use light appearance")
end
