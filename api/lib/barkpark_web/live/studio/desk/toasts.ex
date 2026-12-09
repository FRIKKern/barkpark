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

  Every toast uses the raised BarkUI surface. Success and caution colour the title.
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
      .dk-toasts { position: fixed; inset: auto 20px 84px auto; margin: 0; padding: 0; border: 0; background: none; overflow: visible; color: var(--bark-raised-foreground); }
      .dk-toasts:popover-open { display: flex; flex-direction: column; gap: 12px; }
      .dk-toasts .toast { position: relative; box-sizing: border-box; width: min(380px, calc(100vw - 40px)); display: flex; flex-direction: column; gap: 6px; padding: 7px 40px 8px 12px; border: 1px solid var(--bark-raised-input); border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: var(--bark-raised-background); color: var(--bark-raised-foreground); font-size: 13px; line-height: 19px; }
      .dk-toasts .toast .toast-title strong { font-weight: 600; }
      .dk-toasts .toast :is(.toast-description, .toast-details) { overflow-wrap: anywhere; }
      .dk-toasts .toast .toast-details summary { cursor: pointer; }
      .dk-toasts .toast .toast-close { position: absolute; top: 4.5px; right: 6px; display: grid; place-items: center; width: 25px; height: 25px; padding: 0; border: 0; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: none; color: inherit; cursor: pointer; }
      .dk-toasts .toast .toast-close:hover { background: var(--bark-raised-muted-hover); }
      .dk-toasts .toast[data-timed]::after { content: ""; position: absolute; inset: auto var(--bark-corner) 0; height: 2px; background: var(--bark-raised-input); transform-origin: left; animation: dk-toast-time var(--toast-ms) linear forwards; }
      @keyframes dk-toast-time { from { transform: scaleX(0); } to { transform: scaleX(1); } }
      @media (prefers-reduced-motion: reduce) { .dk-toasts .toast[data-timed]::after { animation: none; display: none; } }
      .dk-toasts .toast[data-tone="positive"] .toast-title { color: var(--bark-raised-success-text); }
      .dk-toasts .toast[data-tone="caution"] .toast-title { color: var(--bark-raised-warning-text); }
    </style>
    """
  end
end
