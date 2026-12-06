defmodule BarkparkWeb.Studio.Desk.Toasts do
  @moduledoc """
  The desk's toasts: what an action did, said at the bottom right as Sanity
  Studio says it, after the TanStack Studio's `Toasts.tsx`
  (task-f227aa4f6a593e09). The desk draws no flash banner: the Studio's
  layout leaves `studio_flash` out on the desk (`:desk_base`), and the old
  Studio keeps it.

  The page holds two things (`host/1`), and `bp-desk-toast.js` does the rest:

    * `#dk-toasts`, the stack. The script fills it (`phx-update="ignore"`) and
      shows it as a manual popover, so a toast sits over an open dialog.
    * `#dk-flash`, the carrier. Every flash the desk raises, its own or the
      Studio's shared handlers' and hooks', is drawn here as words, never as a
      banner. The script shows each as a toast (`:info` in the default tone,
      `:error` as critical) and clears the flash (`lv:clear-flash`).

  A toast the server names itself goes as the `desk:toast` event (`push/2`):
  a publish says "<b>Title</b> was published" in the positive tone (`told/3`).
  Its `title` may hold `%{title}`, which the script fills with `name` in
  bold, so a translation keeps the name where its language puts it.

  Colours are this module's own `rgb()` tokens on `.dk-toasts` (the stack is
  outside the panes' `.dk`), Sanity's as the TanStack Studio measured them.
  """
  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  import Phoenix.LiveView, only: [push_event: 3, clear_flash: 2]

  alias BarkparkWeb.Studio.DocTitle
  alias BarkparkWeb.Studio.StudioLive.Handlers.Doc

  attr :flash, :map, required: true

  @doc "The stack, the flash carrier, the Close button the script copies, and the look."
  def host(assigns) do
    ~H"""
    <div
      id="dk-toasts"
      class="dk-toasts"
      popover="manual"
      phx-update="ignore"
      data-close={gettext("Close")}
      data-details={gettext("Details")}
    >
    </div>
    <div id="dk-flash" hidden>
      <p :if={Phoenix.Flash.get(@flash, :info)} data-kind="info">
        {Phoenix.Flash.get(@flash, :info)}
      </p>
      <p :if={Phoenix.Flash.get(@flash, :error)} data-kind="error">
        {Phoenix.Flash.get(@flash, :error)}
      </p>
    </div>
    <template id="dk-toast-close">
      <button type="button" class="toast-close" aria-label={gettext("Close")}>
        <BarkparkWeb.Icons.desk_icon name="close" size={19} />
      </button>
    </template>
    <.sheet />
    """
  end

  @doc """
  Sends one toast: `tone` is `"default"`, `"positive"`, `"caution"` or
  `"critical"`; `title`, and optionally `name` (bold, in place of
  `%{title}`), `description`, `details`, `key` and `ms`.
  """
  def push(socket, toast) when is_map(toast), do: push_event(socket, "desk:toast", toast)

  @doc """
  After an editor event: a publish that landed says so as Sanity's toast,
  in place of the Studio's "Published" flash. The advisories the publish
  wall queued, and a sheet's word on who can read it, are the description.
  Any other event, or a publish that did not land, is left as it is.
  """
  def told("publish", before, {:noreply, socket}), do: {:noreply, published(before, socket)}
  def told(_event, _before, result), do: result

  defp published(before, socket) do
    %{assigns: assigns} = socket
    doc = assigns[:editor_doc]
    info = Phoenix.Flash.get(assigns.flash, :info)
    said = doc && Doc.publish_success_message(assigns[:editor_type], doc, assigns[:dataset])

    if landed?(before.assigns[:editor_doc], doc) and is_binary(info) and is_binary(said) and
         String.starts_with?(info, said) do
      socket
      |> clear_flash(:info)
      |> push(%{
        tone: "positive",
        title: gettext("%{title} was published", title: "%{title}"),
        name: DocTitle.header(doc, assigns[:editor_schema]),
        description: description(info)
      })
    else
      socket
    end
  end

  # The revision moved: the publish wrote (as `Handlers.Doc` reads it).
  defp landed?(%{rev: before}, %{rev: rev}) when is_binary(rev), do: rev != before
  defp landed?(_before, _doc), do: false

  # What the flash said past "Published": a sheet's sentence, then the
  # advisories (" · " between them, `Shared.with_advisories/2`).
  defp description(info) do
    rest =
      info
      |> String.replace_prefix(gettext("Published"), "")
      |> String.trim_leading(".")
      |> String.trim_leading(" · ")
      |> String.trim()

    if rest == "", do: nil, else: rest
  end

  defp sheet(assigns) do
    ~H"""
    <style>
      .dk-toasts { --dk-toast-bg: rgb(246 246 248); --dk-toast-fg: rgb(36 39 54); --dk-toast-bar: rgb(110 116 142); --dk-toast-muted: rgb(81 88 112); --dk-toast-ring: rgb(227 228 232); --dk-toast-ok-bg: rgb(229 248 238); --dk-toast-ok-fg: rgb(13 92 52); --dk-toast-warn-bg: rgb(253 243 200); --dk-toast-warn-fg: rgb(107 83 0); --dk-toast-error-bg: rgb(255 246 245); --dk-toast-error-fg: rgb(77 23 20); --dk-toast-error-muted: rgb(168 85 79); --dk-toast-error-bar: rgb(239 66 51); --dk-toast-shadow-ring: rgb(110 116 142 / 0.3); --dk-toast-shadow: rgb(114 120 146 / 0.1); --dk-toast-error-ring: rgb(239 66 51 / 0.3); }
      html[data-theme="dark"] .dk-toasts { --dk-toast-bg: rgb(25 26 36); --dk-toast-fg: rgb(228 229 234); --dk-toast-bar: rgb(153 158 179); --dk-toast-muted: rgb(151 156 176); --dk-toast-ring: rgb(42 45 63); --dk-toast-ok-bg: rgb(22 48 31); --dk-toast-ok-fg: rgb(142 226 176); --dk-toast-warn-bg: rgb(59 50 22); --dk-toast-warn-fg: rgb(242 211 107); --dk-toast-error-bg: rgb(36 22 27); --dk-toast-error-fg: rgb(255 223 221); --dk-toast-error-muted: rgb(199 138 133); --dk-toast-error-bar: rgb(248 124 111); --dk-toast-shadow-ring: rgb(121 127 154 / 0.4); --dk-toast-shadow: rgb(0 0 0 / 0.16); --dk-toast-error-ring: rgb(241 74 60 / 0.4); }
      .dk-toasts { position: fixed; inset: auto 20px 84px auto; margin: 0; padding: 0; border: 0; background: none; overflow: visible; color: var(--dk-toast-fg); }
      .dk-toasts:popover-open { display: flex; flex-direction: column; gap: 12px; }
      .dk-toasts .toast { position: relative; box-sizing: border-box; width: min(380px, calc(100vw - 40px)); display: flex; flex-direction: column; gap: 6px; padding: 7px 40px 8px 12px; border-radius: 6px; background: var(--dk-toast-bg); box-shadow: 0 0 0 0.5px var(--dk-toast-shadow-ring), 0 3px 5px -2px var(--dk-toast-shadow), 0 6px 10px 0 var(--dk-toast-shadow), 0 1px 18px 1px var(--dk-toast-shadow); font-size: 13px; line-height: 19px; color: var(--dk-toast-fg); }
      .dk-toasts .toast strong { font-weight: 500; }
      .dk-toasts .toast .toast-title { font-weight: 400; }
      .dk-toasts .toast .toast-title strong { font-weight: 600; }
      .dk-toasts .toast .toast-description, .dk-toasts .toast .toast-details { color: var(--dk-toast-muted); overflow-wrap: anywhere; }
      .dk-toasts .toast .toast-details summary { cursor: pointer; }
      .dk-toasts .toast .toast-close { position: absolute; top: 4.5px; right: 6px; display: grid; place-items: center; width: 25px; height: 25px; padding: 0; border: 0; border-radius: 3px; background: none; color: inherit; cursor: pointer; }
      .dk-toasts .toast .toast-close:hover { background: var(--dk-toast-ring); }
      .dk-toasts .toast .toast-close:focus-visible { outline: 2px solid currentColor; outline-offset: -2px; }
      .dk-toasts .toast[data-timed]::after { content: ""; position: absolute; left: 0; bottom: 0; height: 2px; width: 100%; border-radius: 0 0 0 6px; background: var(--dk-toast-bar); transform-origin: left; animation: dk-toast-time var(--toast-ms) linear forwards; }
      @keyframes dk-toast-time { from { transform: scaleX(0); } to { transform: scaleX(1); } }
      @media (prefers-reduced-motion: reduce) { .dk-toasts .toast[data-timed]::after { animation: none; display: none; } }
      .dk-toasts .toast[data-tone="positive"] { background: var(--dk-toast-ok-bg); box-shadow: inset 0 0 0 1px var(--dk-toast-ring); }
      .dk-toasts .toast[data-tone="positive"] :is(strong, .toast-title) { color: var(--dk-toast-ok-fg); }
      .dk-toasts .toast[data-tone="positive"][data-timed]::after { background: var(--dk-toast-ok-fg); opacity: 0.5; }
      .dk-toasts .toast[data-tone="caution"] { background: var(--dk-toast-warn-bg); box-shadow: inset 0 0 0 1px var(--dk-toast-ring); }
      .dk-toasts .toast[data-tone="caution"] :is(strong, .toast-title) { font-weight: 400; color: var(--dk-toast-warn-fg); }
      .dk-toasts .toast[data-tone="caution"][data-timed]::after { background: var(--dk-toast-warn-fg); opacity: 0.5; }
      .dk-toasts .toast[data-tone="critical"] { background: var(--dk-toast-error-bg); box-shadow: 0 0 0 0.5px var(--dk-toast-error-ring), 0 3px 5px -2px var(--dk-toast-shadow), 0 6px 10px 0 var(--dk-toast-shadow); color: var(--dk-toast-error-fg); }
      .dk-toasts .toast[data-tone="critical"] :is(.toast-description, .toast-details, .toast-close) { color: var(--dk-toast-error-muted); }
      .dk-toasts .toast[data-tone="critical"] .toast-close { top: 4px; right: 4px; }
      .dk-toasts .toast[data-tone="critical"] .toast-details { margin-top: -4px; }
      .dk-toasts .toast[data-tone="critical"][data-timed]::after { background: var(--dk-toast-error-bar); }
    </style>
    """
  end
end
