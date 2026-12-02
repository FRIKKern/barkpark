defmodule BarkparkWeb.Studio.Desk.VisionSaved do
  @moduledoc """
  The desk Vision's saved queries, in a panel on the right, as the TanStack
  Studio's (`Vision.tsx` `SavedQueries`, J37) and Sanity's QueryRecall: Save
  query keeps the query, its perspective and dataset; a row loads it, its
  title renames it, its "Query actions" menu deletes it, and a search
  narrows the list by title. A loaded query that changed since shows
  Sanity's dot ("Edited") and Update, which saves the change over it.

  Personal queries are the editor's own, kept on the server in
  `Barkpark.UserPrefs` key `"vision-queries"` of the page's dataset, as
  `{"queries": [%{"key", "title", "query", "perspective", "dataset",
  "savedAt"}]}`: the key and shape TanStack's `lib/vision-queries.ts` keeps,
  so both Studios list the same queries for an editor. The editor is the
  one the prefs API keys by: the account, else the token's owner
  (`ListMenu`). With neither, nothing is kept and Save is off.

  Each write is one locked op on the pref (`UserPrefs.apply_list_op/5`),
  never a read, change and write of the whole list, so another tab's save
  stays: Save puts the new row first, and a rename, an Update or a Delete
  names its row by key.

  The query being edited lives in the page's script (`bp-desk-vision.js`,
  under `phx-update="ignore"`): `bp-desk-vision-saved.js` sends it here as
  it changes, and with Save and Update; a Load is sent back to it as
  `desk-vision-load`.
  """
  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  import Phoenix.LiveView, only: [push_event: 3]

  alias Barkpark.UserPrefs
  alias BarkparkWeb.Icons
  alias BarkparkWeb.ScopeHelpers
  alias BarkparkWeb.Studio.Desk.Menu

  @pref "vision-queries"
  @field "queries"
  @toast "desk:field-toast"

  @doc "The panel's state for the page's editor and dataset."
  def mount(socket) do
    editor = editor(socket)

    %{
      editor?: editor != nil,
      list: if(editor, do: read(socket, editor), else: []),
      current: nil,
      loaded: nil,
      editing: nil,
      search: ""
    }
  end

  @doc "The panel's events, `vision-saved-*`."
  def handle_event("vision-saved-current", params, socket),
    do: {:noreply, put(socket, current: current(params))}

  def handle_event("vision-saved-search", %{"search" => text}, socket) when is_binary(text),
    do: {:noreply, put(socket, search: String.slice(text, 0, 200))}

  def handle_event("vision-saved-save", params, socket) do
    socket = put(socket, current: current(params))
    now = state(socket).current

    with {user, ws} <- editor(socket),
         true <- valid?(now),
         nil <- dup(state(socket).list, now) do
      row =
        Map.merge(now, %{
          "key" => Ecto.UUID.generate(),
          "title" => gettext("Untitled"),
          "savedAt" => stamp()
        })

      write(socket, {user, ws}, {:push_front, @field, row, nil}, gettext("Query saved"))
    else
      %{} = dup -> {:noreply, already(socket, dup)}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("vision-saved-load", %{"key" => key}, socket) do
    case row(socket, key) do
      %{} = q ->
        now = Map.take(q, ~w(query perspective dataset))

        {:noreply,
         socket
         |> put(loaded: key, current: now)
         |> push_event("desk-vision-load", now)}

      nil ->
        {:noreply, socket}
    end
  end

  def handle_event("vision-saved-rename", %{"key" => key}, socket),
    do: {:noreply, put(socket, editing: if(row(socket, key), do: key))}

  def handle_event("vision-saved-rename-cancel", _params, socket),
    do: {:noreply, put(socket, editing: nil)}

  # Enter (the form's submit) or leaving the box (its blur, `value`).
  def handle_event("vision-saved-title", %{"key" => key} = params, socket) do
    title = String.trim(params["title"] || params["value"] || "")
    socket = put(socket, editing: nil)

    with {user, ws} <- editor(socket),
         %{} = q <- row(socket, key),
         true <- title != "" and title != q["title"] do
      write(socket, {user, ws}, {:replace_by_key, @field, Map.put(q, "title", title), nil}, nil)
    else
      _ -> {:noreply, socket}
    end
  end

  # Sanity's Update: the loaded query, changed, saved over its row, unless
  # another saved row already is that query.
  def handle_event("vision-saved-update", %{"key" => key} = params, socket) do
    socket = put(socket, current: current(params))
    now = state(socket).current

    with {user, ws} <- editor(socket),
         true <- valid?(now),
         %{} = q <- row(socket, key),
         nil <- dup(Enum.reject(state(socket).list, &(&1["key"] == key)), now) do
      q = q |> Map.merge(now) |> Map.put("savedAt", stamp())
      write(socket, {user, ws}, {:replace_by_key, @field, q, nil}, gettext("Query saved"))
    else
      %{"key" => _} = dup -> {:noreply, already(socket, dup)}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("vision-saved-delete", %{"key" => key}, socket) when is_binary(key) do
    case editor(socket) do
      {user, ws} -> write(socket, {user, ws}, {:remove_by_key, @field, key, nil}, nil)
      nil -> {:noreply, socket}
    end
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  attr :saved, :map, required: true

  @doc "The panel, beside the Vision form (`Vision.tool/1`)."
  def panel(assigns) do
    assigns = assign(assigns, shown: shown(assigns.saved))

    ~H"""
    <aside id="dk-vision-saved" class="dk-vision-saved" aria-label={gettext("Saved queries")}>
      <header class="dk-vision-saved-top">
        <h2 class="dk-vision-label">{gettext("Saved queries")}</h2>
        <button
          type="button"
          class="icon-btn"
          aria-label={gettext("Save query")}
          title={gettext("Save query")}
          disabled={!@saved.editor?}
          data-vision-saved-save
        >
          <Icons.desk_icon name="add" size={21} />
        </button>
      </header>
      <form class="dk-vision-saved-search" phx-change="vision-saved-search" onsubmit="return false">
        <Icons.desk_icon name="search" size={21} />
        <input
          class="dk-vision-input"
          type="search"
          name="search"
          value={@saved.search}
          placeholder={gettext("Search queries")}
          aria-label={gettext("Search queries")}
          phx-debounce="150"
        />
      </form>
      <p :if={!@saved.editor?} class="dk-vision-saved-note">
        {gettext("Saved queries are kept for a signed-in editor.")}
      </p>
      <ul class="dk-vision-saved-list">
        <li
          :for={q <- @shown}
          class="dk-vision-saved-row"
          data-selected={q["key"] == @saved.loaded && ""}
        >
          <div class="dk-vision-saved-head">
            <form
              :if={@saved.editing == q["key"]}
              phx-submit="vision-saved-title"
              phx-keydown="vision-saved-rename-cancel"
              phx-key="Escape"
            >
              <input type="hidden" name="key" value={q["key"]} />
              <input
                class="dk-vision-input"
                name="title"
                value={q["title"]}
                aria-label={gettext("Title")}
                autofocus
                phx-blur="vision-saved-title"
                phx-value-key={q["key"]}
              />
            </form>
            <button
              :if={@saved.editing != q["key"]}
              type="button"
              class="dk-vision-saved-title"
              title={gettext("Rename")}
              phx-click="vision-saved-rename"
              phx-value-key={q["key"]}
            >
              {q["title"]}
            </button>
            <span
              :if={edited?(@saved, q)}
              class="dk-vision-saved-edited"
              role="img"
              aria-label={gettext("Edited")}
            >
            </span>
            <button
              type="button"
              id={"dk-vsq-#{q["key"]}-button"}
              class="icon-btn"
              popovertarget={"dk-vsq-#{q["key"]}"}
              aria-haspopup="menu"
              aria-label={gettext("Query actions")}
            >
              <span aria-hidden="true">…</span>
            </button>
            <div
              id={"dk-vsq-#{q["key"]}"}
              popover
              role="menu"
              aria-labelledby={"dk-vsq-#{q["key"]}-button"}
              class="dk-menu dk-vision-saved-menu"
            >
              <Menu.item
                role="menuitem"
                tabindex="-1"
                icon="trash"
                danger
                popovertarget={"dk-vsq-#{q["key"]}"}
                popovertargetaction="hide"
                phx-click="vision-saved-delete"
                phx-value-key={q["key"]}
              >{gettext("Delete")}</Menu.item>
            </div>
          </div>
          <button
            type="button"
            class="dk-vision-saved-load"
            aria-label={gettext("Load query %{title}", title: q["title"])}
            title={"#{q["dataset"]} · #{q["query"]}"}
            phx-click="vision-saved-load"
            phx-value-key={q["key"]}
          >
            <code class="dk-vision-saved-code">{q["query"]}</code>
            <span class="dk-vision-saved-meta">
              <Icons.desk_icon name="lock" size={17} />
              <span class="dk-vision-saved-badge">{gettext("Personal")}</span>
              <span aria-hidden="true">•</span>
              <time datetime={q["savedAt"]}>{when_saved(q["savedAt"])}</time>
            </span>
          </button>
          <button
            :if={edited?(@saved, q)}
            type="button"
            class="dk-vision-fetch dk-vision-saved-update"
            data-vision-saved-update={q["key"]}
          >
            {gettext("Update")}
          </button>
        </li>
      </ul>
    </aside>
    """
  end

  # Newest first, as Sanity lists them; the search is over titles.
  defp shown(%{list: list, search: search}) do
    text = search |> String.trim() |> String.downcase()

    list
    |> Enum.filter(&String.contains?(String.downcase(&1["title"] || ""), text))
    |> Enum.sort_by(&(&1["savedAt"] || ""), :desc)
  end

  defp edited?(%{loaded: key, current: %{} = now}, %{"key" => key} = q), do: !same?(q, now)
  defp edited?(_saved, _q), do: false

  defp same?(a, b),
    do:
      String.trim(a["query"] || "") == String.trim(b["query"] || "") and
        a["perspective"] == b["perspective"] and a["dataset"] == b["dataset"]

  defp dup(list, now), do: Enum.find(list, &same?(&1, now))

  defp already(socket, dup) do
    push_event(socket, @toast, %{
      tone: "default",
      title: gettext("Query already saved"),
      description: "#{dup["title"]} - #{when_saved(dup["savedAt"])}"
    })
  end

  # One locked op on the pref; the list it answers is the one shown.
  defp write(socket, {user, ws}, op, done) do
    case UserPrefs.apply_list_op(user, ws, socket.assigns.dataset, @pref, op) do
      {:ok, value} ->
        socket = put(socket, list: rows(value))

        {:noreply,
         if(done, do: push_event(socket, @toast, %{tone: "default", title: done}), else: socket)}

      {:error, _} ->
        {:noreply,
         push_event(socket, @toast, %{tone: "critical", title: gettext("Error saving query")})}
    end
  end

  defp read(socket, {user, ws}),
    do: rows(UserPrefs.get(user, ws, socket.assigns.dataset, @pref))

  # The stored rows; anything else in the pref (an older shape) lists none.
  defp rows(%{@field => list}) when is_list(list),
    do: Enum.filter(list, &(is_map(&1) and is_binary(&1["key"]) and is_binary(&1["query"])))

  defp rows(_value), do: []

  defp row(socket, key), do: Enum.find(state(socket).list, &(&1["key"] == key))

  defp current(params) do
    %{
      "query" => text(params["query"], 32_753),
      "perspective" => text(params["perspective"], 32),
      "dataset" => text(params["dataset"], 128)
    }
  end

  defp text(value, max) when is_binary(value), do: String.slice(value, 0, max)
  defp text(_value, _max), do: ""

  defp valid?(%{"query" => query}), do: String.trim(query) != ""
  defp valid?(_now), do: false

  defp stamp, do: DateTime.utc_now() |> DateTime.truncate(:millisecond) |> DateTime.to_iso8601()

  defp when_saved(iso) when is_binary(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, at, _} -> Calendar.strftime(at, "%b %-d, %Y, %H:%M")
      _ -> iso
    end
  end

  defp when_saved(_iso), do: ""

  defp state(socket), do: socket.assigns[:vision_saved] || %{list: [], current: nil}

  defp put(socket, changes),
    do:
      Phoenix.Component.assign(socket, :vision_saved, Map.merge(state(socket), Map.new(changes)))

  # The editor a pref is kept for, as the prefs API finds one: the account,
  # else the owner of the token (`ListMenu`). None, no pref.
  defp editor(socket) do
    user =
      case socket.assigns do
        %{current_user: %{id: id}} when is_binary(id) -> id
        %{api_token: %{owner_user_id: id}} when is_binary(id) -> id
        _ -> nil
      end

    ws = socket |> ScopeHelpers.scope_opts() |> Keyword.get(:workspace_id)
    if is_binary(user) and is_binary(ws), do: {user, ws}
  end
end
