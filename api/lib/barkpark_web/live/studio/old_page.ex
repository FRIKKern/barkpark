defmodule BarkparkWeb.Studio.OldPage do
  @moduledoc """
  A Studio page that was open while the server was updated (task-80969198796a51dd).

  It keeps the editors the former version drew, and `phx-update="ignore"` keeps
  them through every reconnect. One that did not show all of a text posted it
  without what it did not show, and the save took that out of the store. The
  same page has the former version's scripts, so nothing it sends can be trusted
  to mean what it means today.

  ## Which page is old

  The page a server renders carries `@version` in its signed LiveView session
  (`session/1`, `live_session :scoped_studio` in the router). The page sends the
  session back on its first connect and on every reconnect, unchanged for as
  long as it lives, whatever is drawn in it later. None, or a lower number, is
  an old page. A restart or a deploy with the same number is noticed by nobody.

  ## What an old page can do

  Nothing that is stored. Every event of the page is stopped first
  (`on_mount/4`), every event of a LiveComponent in it by the same rule
  (`attach_component/1`), and every message to it (`watch/1`): no debounced
  save, no other editor's change, no pick a component sent.

  ## What the person sees

  The page is drawn once more as it was, so LiveView keeps its inputs, with a
  cover over it that has LiveView send the editor form (`cover/1`). It needs no
  script of the former version. What the form holds is compared with the store:

    * nothing that is not stored, on a reconnect: the page is loaded again, at
      the same address;
    * words that are not stored: they are shown to copy, with a Reload link. The
      editor is taken away, so nothing else can be used;
    * an open document with no such form (the block editor), or no answer: the
      message, over the page as it is, to read and copy.

  A page is loaded again by itself only on a reconnect. On its first connect (a
  page from a cache) it always gets the message, so none goes round and round.
  """

  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  import Phoenix.LiveView,
    only: [attach_hook: 4, connected?: 1, get_connect_params: 1, redirect: 2]

  alias Barkpark.Content
  alias Barkpark.Content.PortableText
  alias BarkparkWeb.Studio.DeskLive
  alias BarkparkWeb.Studio.StudioLive
  alias BarkparkWeb.Studio.StudioLive.Handlers.Lifecycle
  alias BarkparkWeb.Studio.StudioLive.Handlers.RichTextRemote.FormPath
  alias BarkparkWeb.Studio.StudioLive.Path
  alias BarkparkWeb.Studio.StudioLive.Shared
  alias Phoenix.LiveView.JS

  # RAISE THIS when a page of the version before must not write: an editor is
  # drawn otherwise from the same value, or a post of the page means another
  # thing. Every page open during that update is then stopped as above.
  @version 1

  @key "studio_page"
  @flag {__MODULE__, :old}
  # How long the form is waited for.
  @wait_ms 5_000

  @doc """
  The page's number, for the `live_session` that renders Studio. (`conn.private`
  is the server's own; a test renders a page of another version with it.)
  """
  def session(conn), do: %{@key => Map.get(conn.private, :studio_page, @version)}

  @doc "Whether the page a socket belongs to is of a former version."
  def old?(%{@key => page}) when is_integer(page), do: page < @version
  def old?(_session), do: true

  @doc "First in the `live_session`: an old page's events reach nothing after this."
  def on_mount(:gate, _params, session, socket) do
    if connected?(socket) and socket.view in [DeskLive, StudioLive] and old?(session) do
      Process.put(@flag, true)
      Process.send_after(self(), {__MODULE__, :no_answer}, @wait_ms)

      {:cont,
       socket
       |> assign(:old_page, %{
         state: :asking,
         again?: DeskLive.rejoin?(get_connect_params(socket)),
         uri: nil,
         words: []
       })
       |> attach_hook(:old_page, :handle_event, &event/3)
       |> attach_hook(:old_page_uri, :handle_params, &params/3)}
    else
      {:cont, socket}
    end
  end

  @doc """
  From the views' own `mount/3`, after the hooks that end a session (they must
  still hear of it): no other message reaches an old page.
  """
  def watch(%{assigns: %{old_page: %{}}} = socket),
    do: attach_hook(socket, :old_page_info, :handle_info, &info/2)

  def watch(socket), do: socket

  @doc """
  The same stop for a LiveComponent's events, which pass none of the page's
  hooks (`ComponentReadMemo.attach/1`, which each of them calls as it mounts).
  """
  def attach_component(socket) do
    if Process.get(@flag),
      do: attach_hook(socket, :old_page, :handle_event, fn _event, _params, s -> {:halt, s} end),
      else: socket
  end

  # The first call loads the document, so the page is drawn as it was. A later
  # one (Back) leaves it: loaded from the server, not patched into an old page.
  defp params(_params, uri, socket) do
    %{path: path, query: query} = URI.parse(uri)
    to = if query, do: "#{path}?#{query}", else: path

    case socket.assigns.old_page do
      %{uri: nil} = page -> {:cont, assign(socket, :old_page, %{page | uri: to})}
      _ -> {:halt, redirect(socket, to: to)}
    end
  end

  # The cover has the form submitted, then says it has asked.
  defp event("save", %{"doc" => _} = params, %{assigns: %{old_page: %{state: :asking}}} = socket),
    do: {:halt, tell(socket, unsaved(socket, params))}

  defp event("old-page-asked", _params, %{assigns: %{old_page: %{state: :asking}}} = socket) do
    if is_map(socket.assigns[:editor_doc]),
      do: {:halt, told(socket, :readable, [])},
      else: {:halt, tell(socket, [])}
  end

  defp event(_event, _params, socket), do: {:halt, socket}

  defp info({__MODULE__, :no_answer}, %{assigns: %{old_page: %{state: :asking}}} = socket),
    do: {:halt, told(socket, :readable, [])}

  defp info(_message, socket), do: {:halt, socket}

  defp tell(%{assigns: %{old_page: %{again?: true, uri: uri}}} = socket, [])
       when is_binary(uri),
       do: redirect(socket, to: uri)

  defp tell(socket, words), do: told(socket, :alone, words)

  defp told(socket, state, words),
    do: assign(socket, :old_page, %{socket.assigns.old_page | state: state, words: words})

  @doc "Whether the page's own content is taken away: the message stands alone."
  def alone?(%{state: :alone}), do: true
  def alone?(_page), do: false

  # ── What the form holds that the store does not ─────────────────────────────

  # `[{label, words}]`, in the order of the schema. A value is compared as a
  # person reads it, a rich text by its words: the former version drew one
  # without names, and that alone is no typing.
  defp unsaved(socket, params) do
    schema = socket.assigns[:editor_schema]
    names = Path.field_names(schema)
    stored = Content.doc_to_form(Lifecycle.base_doc(socket), schema)

    leaves =
      params
      |> Path.unmangle_params(names)
      |> Enum.flat_map(fn
        {"doc", %{} = doc} -> leaves(doc, [])
        {"doc[" <> _ = name, value} -> leaves(value, Path.parse_path(name))
        _ -> []
      end)

    leaves
    |> Enum.reject(fn {path, _value} -> Enum.any?(path, &match?("_" <> _, &1)) end)
    |> Enum.flat_map(fn {path, value} ->
      rich? = rich?(Shared.find_field_by_path(socket, path))
      {typed, was} = {read(value, rich?), read(FormPath.get(stored, path), rich?)}

      if typed in ["", "false"] or was in [:other, typed] or listed?(stored, path, value),
        do: [],
        else: [{Enum.find_index(names, &(&1 == hd(path))) || 0, label(schema, path), typed}]
    end)
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.map(fn {_at, label, typed} -> {label, typed} end)
  end

  # A list of ticks posts a blank first, so its values sit one place later than
  # stored: the same value anywhere in the stored list is no typing.
  defp listed?(stored, path, value) do
    list = is_integer(List.last(path)) && FormPath.get(stored, Enum.drop(path, -1))
    is_list(list) and Enum.any?(list, &(read(&1, false) == value))
  end

  defp leaves(value, path) when is_binary(value), do: [{path, value}]

  defp leaves(%{} = map, path) when not is_struct(map),
    do: Enum.flat_map(map, fn {key, value} -> leaves(value, path ++ [step(key)]) end)

  defp leaves(list, path) when is_list(list) do
    list |> Enum.with_index() |> Enum.flat_map(fn {value, i} -> leaves(value, path ++ [i]) end)
  end

  defp leaves(_value, _path), do: []

  defp step(key) do
    case Integer.parse(key) do
      {i, ""} -> i
      _ -> key
    end
  end

  defp rich?(%{"type" => type}), do: type in ["richText", "localizedText"]
  defp rich?(_field), do: false

  defp read(nil, _rich?), do: ""
  defp read(value, _rich?) when is_boolean(value) or is_number(value), do: to_string(value)
  defp read(%{"_ref" => id}, _rich?) when is_binary(id), do: id
  defp read(%{"current" => slug}, _rich?) when is_binary(slug), do: slug
  defp read(html, true) when is_binary(html), do: html |> PortableText.from_html() |> words()
  defp read(text, false) when is_binary(text), do: tidy(text)

  # Read as the editor's HTML, as the page's own value is.
  defp read(blocks, true) when is_list(blocks),
    do: blocks |> PortableText.to_html() |> read(true)

  defp read(_value, _rich?), do: :other

  defp words(blocks) do
    blocks
    |> Enum.map_join("\n", fn block ->
      for %{"text" => text} <- block["children"] || [], into: "", do: text
    end)
    |> tidy()
  end

  defp tidy(text) do
    text
    |> String.replace("\r\n", "\n")
    |> String.replace("\u00A0", " ")
    |> String.replace(~r/[ \t]+/, " ")
    |> String.trim()
  end

  defp label(schema, [key | rest]) do
    fields = if is_map(schema), do: Map.get(schema, :fields) || [], else: []
    title = Enum.find_value(fields, key, &(match?(%{"name" => ^key}, &1) && &1["title"]))
    Enum.join([title || key | Enum.map(rest, &if(is_integer(&1), do: &1 + 1, else: &1))], " / ")
  end

  # ── The cover ───────────────────────────────────────────────────────────────

  attr :page, :any, required: true, doc: "the `:old_page` assign; nil for a page of today"

  @doc "Over an old page (the Studio layout): the question to it, then the message."
  def cover(assigns) do
    ~H"""
    <div
      :if={match?(%{state: :asking}, @page)}
      id="old-page-asking"
      phx-mounted={JS.dispatch("submit", to: "#editor-form") |> JS.push("old-page-asked")}
      style="position:fixed;inset:0;z-index:2147483647;cursor:progress"
    >
    </div>
    <div
      :if={match?(%{state: state} when state in [:alone, :readable], @page)}
      id="old-page"
      data-old-page={@page.state}
      role="alertdialog"
      aria-labelledby="old-page-title"
      style={"position:fixed;inset:0 0 #{if @page.state == :alone, do: "0", else: "auto"} 0;z-index:2147483647;overflow:auto;padding:24px;background:var(--background, #fff);color:var(--foreground, #111);border-bottom:1px solid var(--border, #ccc)"}
    >
      <div style="max-width:720px;margin:0 auto">
        <h1 id="old-page-title" style="font-size:20px;font-weight:600;margin:0 0 8px">
          {gettext("Barkpark has been updated.")}
        </h1>
        <p style="margin:0 0 16px">
          <%= if @page.words == [] and @page.state == :alone do %>
            {gettext("Reload to go on.")}
          <% else %>
            {gettext("Copy what you have just written, then reload.")}
          <% end %>
        </p>
        <%= for {label, words} <- @page.words do %>
          <h2 style="font-size:14px;font-weight:600;margin:16px 0 4px">{label}</h2>
          <pre style="margin:0;padding:12px;border:1px solid var(--border, #ccc);border-radius:6px;font:inherit;white-space:pre-wrap;word-break:break-word;user-select:text">{words}</pre>
        <% end %>
        <p style="margin:16px 0 0">
          <a class="btn btn-primary" href={@page.uri || ""} data-old-page-reload>{gettext("Reload")}</a>
        </p>
      </div>
    </div>
    """
  end
end
