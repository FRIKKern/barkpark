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

  Each write reads the current pref under the lock
  (`UserPrefs.apply_list_op/5`). Save checks for duplicates there. Rename,
  Update and Delete name the row by key and change only what the action edits.

  The query being edited lives in the page's script (`bp-desk-vision.js`,
  under `phx-update="ignore"`): `bp-desk-vision-saved.js` sends it here as
  it changes, and with Save and Update; a Load is sent back to it as
  `desk-vision-load`. The page selects the row after applying the load.
  """
  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  import Phoenix.LiveView, only: [push_event: 3]

  alias Barkpark.UserPrefs
  alias BarkparkWeb.Icons
  alias BarkparkWeb.ScopeHelpers
  alias BarkparkWeb.Studio.DateFormat
  alias BarkparkWeb.Studio.Desk.Vision

  @pref "vision-queries"
  @field "queries"
  @toast "desk:field-toast"
  @title_limit 120
  @row_limit 50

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
         true <- valid?(now) do
      row =
        Map.merge(now, %{
          "key" => Ecto.UUID.generate(),
          "title" => gettext("Untitled"),
          "savedAt" => stamp()
        })

      insert = fn list ->
        saved = valid_rows(list)

        cond do
          duplicate = dup(saved, now) -> {:error, {:duplicate, duplicate, saved}}
          length(saved) >= @row_limit -> {:error, {:full, saved}}
          true -> {:ok, [row | list]}
        end
      end

      with_title(socket, row["title"], fn ->
        write(socket, {user, ws}, {:edit, @field, insert, true}, gettext("Query saved"))
      end)
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("vision-saved-load", %{"key" => key}, socket) do
    with %{} = q <- row(socket, key),
         :ok <- Vision.saved_scope(socket.assigns, q) do
      {:noreply,
       push_event(socket, "desk-vision-load", Map.take(q, ~w(key query perspective dataset)))}
    else
      nil -> {:noreply, socket}
      reason -> unavailable(socket, reason)
    end
  end

  def handle_event("vision-saved-loaded", %{"key" => key} = params, socket) do
    if row(socket, key),
      do: {:noreply, put(socket, loaded: key, current: current(params))},
      else: {:noreply, socket}
  end

  def handle_event("vision-saved-load-unavailable", %{"reason" => "dataset"}, socket),
    do: unavailable(socket, :dataset)

  def handle_event("vision-saved-load-unavailable", %{"reason" => "perspective"}, socket),
    do: unavailable(socket, :perspective)

  def handle_event("vision-saved-rename", %{"key" => key}, socket),
    do: {:noreply, put(socket, editing: if(row(socket, key), do: key))}

  def handle_event("vision-saved-rename-cancel", _params, socket),
    do: {:noreply, put(socket, editing: nil)}

  # Enter (the form's submit) or leaving the box (its blur, `value`).
  def handle_event("vision-saved-title", %{"key" => key} = params, socket) when is_binary(key) do
    socket = put(socket, editing: nil)

    with {user, ws} <- editor(socket),
         title when is_binary(title) <- Map.get(params, "title", params["value"]),
         title when title != "" <- String.trim(title) do
      with_title(socket, title, fn ->
        edit = fn list -> change_row(list, key, &{:ok, Map.put(&1, "title", title)}) end
        write(socket, {user, ws}, {:edit, @field, edit, false}, nil)
      end)
    else
      _ -> {:noreply, socket}
    end
  end

  # Sanity's Update: the loaded query, changed, saved over its row, unless
  # another saved row already is that query.
  def handle_event("vision-saved-update", %{"key" => key} = params, socket)
      when is_binary(key) do
    socket = put(socket, current: current(params))
    now = state(socket).current

    with {user, ws} <- editor(socket),
         true <- valid?(now) do
      edit = fn list ->
        change_row(list, key, fn q ->
          saved = valid_rows(list)

          case dup(Enum.reject(saved, &(&1["key"] == key)), now) do
            nil -> {:ok, q |> Map.merge(now) |> Map.put("savedAt", stamp())}
            duplicate -> {:error, {:duplicate, duplicate, saved}}
          end
        end)
      end

      write(socket, {user, ws}, {:edit, @field, edit, false}, gettext("Query saved"))
    else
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
  attr :skin, :string, required: true

  @doc "The panel, beside the Vision form (`Vision.tool/1`)."
  def panel(assigns) do
    assigns = assign(assigns, shown: shown(assigns.saved))

    ~H"""
    <aside id="dk-vision-saved" class="dk-vision-saved" data-skin={@skin} aria-label={gettext("Saved queries")}>
      <link rel="stylesheet" href="/barkui/tokens.css" />
      <header class="dk-vision-saved-top">
        <h2>{gettext("Saved queries")}</h2>
        <button
          type="button"
          class="dk-vision-saved-icon"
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
          class="dk-vision-saved-input"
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
                class="dk-vision-saved-input"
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
              id={menu_id(q) <> "-button"}
              class="dk-vision-saved-icon"
              popovertarget={menu_id(q)}
              aria-haspopup="menu"
              aria-expanded="false"
              aria-label={gettext("Query actions")}
            >
              <span aria-hidden="true">…</span>
            </button>
            <div
              id={menu_id(q)}
              popover
              role="menu"
              aria-labelledby={menu_id(q) <> "-button"}
              class="dk-vision-saved-menu"
            >
              <button
                type="button"
                class="dk-vision-saved-delete"
                role="menuitem"
                tabindex="-1"
                popovertarget={menu_id(q)}
                popovertargetaction="hide"
                phx-click="vision-saved-delete"
                phx-value-key={q["key"]}
              >
                <Icons.desk_icon name="trash" size={21} />
                {gettext("Delete")}
              </button>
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
            class="dk-vision-saved-update"
            data-vision-saved-update={q["key"]}
          >
            {gettext("Update")}
          </button>
        </li>
      </ul>
    </aside>
    """
  end

  defp menu_id(%{"key" => key}), do: "dk-vsq-" <> Base.url_encode64(key, padding: false)

  # Newest first, as Sanity lists them; the search is over titles.
  defp shown(%{list: list, search: search}) do
    text = search |> String.trim() |> String.downcase()

    list
    |> Enum.filter(&String.contains?(String.downcase(&1["title"]), text))
    |> Enum.sort_by(& &1["savedAt"], :desc)
  end

  defp edited?(%{loaded: key, current: %{} = now}, %{"key" => key} = q), do: !same?(q, now)
  defp edited?(_saved, _q), do: false

  defp same?(a, b),
    do:
      String.trim(a["query"]) == String.trim(b["query"]) and
        a["perspective"] == b["perspective"] and a["dataset"] == b["dataset"]

  defp dup(list, now), do: Enum.find(list, &same?(&1, now))

  defp change_row(list, key, edit) do
    with index when is_integer(index) <-
           Enum.find_index(list, &(match?(%{"key" => ^key}, &1) and valid_row?(&1))),
         {:ok, row} <- edit.(Enum.at(list, index)) do
      {:ok, List.replace_at(list, index, row)}
    else
      nil -> {:error, {:missing, valid_rows(list)}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp with_title(socket, title, save) do
    if String.length(title) <= @title_limit do
      save.()
    else
      notice(
        socket,
        gettext("Query titles must be %{max} characters or fewer.", max: @title_limit)
      )
    end
  end

  defp unavailable(socket, :dataset),
    do: notice(socket, gettext("Could not load query. Its dataset is unavailable."))

  defp unavailable(socket, :perspective),
    do: notice(socket, gettext("Could not load query. Its perspective is unavailable."))

  defp notice(socket, title),
    do: {:noreply, push_event(socket, @toast, %{tone: "default", title: title})}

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
      {:ok, nil} ->
        {:noreply, put(socket, list: [])}

      {:ok, value} ->
        socket = put(socket, list: rows(value))

        {:noreply,
         if(done, do: push_event(socket, @toast, %{tone: "default", title: done}), else: socket)}

      {:error, {:duplicate, duplicate, list}} ->
        {:noreply, socket |> put(list: list) |> already(duplicate)}

      {:error, {:full, list}} ->
        notice(
          put(socket, list: list),
          gettext("You can save up to %{max} queries. Delete a saved query to make room.",
            max: @row_limit
          )
        )

      {:error, {:missing, list}} ->
        {:noreply, put(socket, list: list)}

      {:error, _} ->
        {:noreply,
         push_event(socket, @toast, %{tone: "critical", title: gettext("Error saving query")})}
    end
  end

  defp read(socket, {user, ws}),
    do: rows(UserPrefs.get(user, ws, socket.assigns.dataset, @pref))

  # The stored rows; anything else in the pref (an older shape) lists none.
  defp rows(%{@field => list}) when is_list(list), do: valid_rows(list)
  defp rows(_value), do: []

  defp valid_rows(list),
    do: list |> Enum.filter(&valid_row?/1) |> Enum.uniq_by(& &1["key"])

  defp valid_row?(%{
         "key" => key,
         "title" => title,
         "query" => query,
         "perspective" => perspective,
         "dataset" => dataset,
         "savedAt" => stamp
       }) do
    Enum.all?([key, title, query, perspective, dataset, stamp], &nonblank?/1) and
      match?({:ok, _, _}, DateTime.from_iso8601(stamp))
  end

  defp valid_row?(_row), do: false

  defp nonblank?(value),
    do: is_binary(value) and String.valid?(value) and String.trim(value) != ""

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

  defp valid?(%{"query" => query, "perspective" => perspective, "dataset" => dataset}),
    do: Enum.all?([query, perspective, dataset], &nonblank?/1)

  defp stamp, do: DateTime.utc_now() |> DateTime.truncate(:millisecond) |> DateTime.to_iso8601()

  defp when_saved(iso) do
    {:ok, at, _} = DateTime.from_iso8601(iso)
    DateFormat.strftime(at, gettext("%b %-d, %Y, %H:%M"))
  end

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
