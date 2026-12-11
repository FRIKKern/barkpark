defmodule BarkparkWeb.Studio.PairDeviceLive do
  @moduledoc """
  **Pair a device** (`…/studio/_pair`): the Studio half of pairing a phone app
  with a code (`Barkpark.Auth.AppPairings`).

  The signed-in user types the code the app shows, sees the device name the app
  sent, when the code was started and the network it came from (coarse: an
  IPv4 /24 or an IPv6 /48, never the full address), passes step-up and
  approves. A code started long ago or from an unexpected network is one
  someone else may have sent. The app then collects a token owned and
  minted by this user, bound to this workspace. The token is never shown here:
  only the app that started the pairing can collect it.

  ## Who may approve

  Only a signed-in account, for itself. A token-only session (an API token
  pasted at `/login`) gets a one-line refusal: a token has no account to pair
  for. The login session is re-verified at submit
  (`Accounts.verify_user_session/1`), so a session revoked since mount is
  refused, and the approver must still hold an owner, admin or member seat in
  this workspace.

  ## Step-up

  The personal-token mint's: a session that presented an MFA factor within the
  step-up window approves as it is; otherwise the current password is asked
  for, through the per-user re-check budget every password door shares. An
  account that signs in only through Cloud or single sign-on has no password,
  so it can pair only right after an MFA sign-in.

  ## Limits

  Each code lookup draws on a per-user and a per-IP budget
  (`AppPairings.allow?/3`); a wrong password counts against the pairing. The
  password is read from the submit params, checked and dropped, never assigned
  or rendered back.
  """

  use BarkparkWeb, :live_view

  import BarkparkWeb.Studio.PageScroll
  import BarkparkWeb.StudioComponents.Controls

  alias Barkpark.Accounts
  alias Barkpark.Accounts.{User, UserSession}
  alias Barkpark.Auth.AppPairings
  alias Barkpark.Quiz.SpawnBudget

  @impl true
  def mount(_params, session, socket) do
    raw =
      case session["user_session"] do
        raw when is_binary(raw) and raw != "" -> String.trim(raw)
        _ -> nil
      end

    info =
      if connected?(socket),
        do: %{
          peer_data: get_connect_info(socket, :peer_data),
          x_headers: get_connect_info(socket, :x_headers) || []
        },
        else: %{}

    ip =
      case SpawnBudget.principal(info) do
        {:client_ip, ip} -> ip
        :fallback -> "fallback"
      end

    {:ok,
     assign(socket,
       page_title: gettext("Pair a device"),
       # Kept server-side only, never rendered (as `AccountLive`).
       user_session_raw: raw,
       limiter_source: info,
       client_ip: ip,
       stage: :enter,
       pairing: nil,
       mfa_fresh?: false,
       error: nil,
       attempt: 0
     )}
  end

  @impl true
  def handle_event("lookup", params, socket) do
    socket = assign(socket, attempt: socket.assigns.attempt + 1)

    with {:user, {%User{} = user, %UserSession{} = sess}} <- {:user, live_user(socket)},
         {:budget, true} <- {:budget, lookup_budget?(socket, user)},
         {:ok, pairing} <- AppPairings.find_pending(params["code"]) do
      {:noreply,
       assign(socket,
         stage: :confirm,
         pairing: %{
           id: pairing.id,
           device_name: pairing.device_name,
           started_at: pairing.inserted_at,
           network: pairing.started_network
         },
         mfa_fresh?: UserSession.mfa_fresh?(sess),
         error: nil
       )}
    else
      {:user, _} -> session_ended(socket)
      {:budget, false} -> {:noreply, assign(socket, error: too_many())}
      {:error, :not_found} -> {:noreply, assign(socket, error: no_match())}
    end
  end

  def handle_event("approve", params, %{assigns: %{stage: :confirm, pairing: %{id: id}}} = socket) do
    socket = assign(socket, attempt: socket.assigns.attempt + 1)
    ws_id = socket.assigns[:current_workspace] && socket.assigns.current_workspace.id

    with {:user, {%User{} = user, %UserSession{} = sess}} <- {:user, live_user(socket)},
         {:ok, _pairing} <- AppPairings.approve(id, user, sess, params["password"], ws_id) do
      {:noreply, assign(socket, stage: :done, error: nil)}
    else
      {:user, _} -> session_ended(socket)
      {:error, reason} -> {:noreply, approve_error(socket, reason)}
    end
  end

  def handle_event("cancel", _params, socket),
    do: {:noreply, assign(socket, stage: :enter, pairing: nil, error: nil)}

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp approve_error(socket, :step_up_required),
    do: assign(socket, error: gettext("Enter your current password to approve."))

  defp approve_error(socket, :invalid_password),
    do: assign(socket, error: gettext("That password is not correct. Nothing was paired."))

  defp approve_error(socket, :reauth_rate_limited),
    do: assign(socket, error: too_many())

  defp approve_error(socket, :no_seat),
    do:
      assign(socket,
        error: gettext("You need a seat in this workspace to pair a device with it.")
      )

  # Expired, locked or already approved since the lookup: start over.
  defp approve_error(socket, _reason),
    do: assign(socket, stage: :enter, pairing: nil, error: no_match())

  # The account the `user_session` cookie resolves to right now, and only when
  # it is the account this page mounted for.
  defp live_user(%{assigns: %{user_session_raw: raw, current_user: %User{id: uid}}})
       when is_binary(raw) do
    case Accounts.verify_user_session(raw) do
      {%User{id: ^uid}, _session} = found -> found
      _ -> nil
    end
  end

  defp live_user(_socket), do: nil

  defp lookup_budget?(socket, %User{id: uid}) do
    source = socket.assigns.limiter_source

    AppPairings.allow?(:lookup_user, source, uid) and
      AppPairings.allow?(:lookup_ip, source, socket.assigns.client_ip)
  end

  defp session_ended(socket) do
    {:noreply,
     socket
     |> put_flash(:error, gettext("Your session has ended. Sign in again to continue."))
     |> redirect(to: "/login")}
  end

  defp no_match,
    do:
      gettext(
        "No device is waiting with that code. Check the code in the app; a code works once, for 10 minutes."
      )

  defp too_many, do: gettext("Too many attempts. Wait a few minutes and try again.")

  # "x minutes ago", read when the confirm step renders.
  defp started_ago(%DateTime{} = started_at) do
    case div(max(DateTime.diff(DateTime.utc_now(), started_at), 0), 60) do
      0 -> gettext("less than a minute ago")
      minutes -> ngettext("1 minute ago", "%{count} minutes ago", minutes)
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.studio_page_scroll>
      <div
        class="pair-device-live"
        style="max-width: 720px; margin: 32px auto; padding: 0 24px; font-family: var(--font);"
      >
        <h1 class="h1" style="margin-bottom: 4px;">{gettext("Pair a device")}</h1>

        <%= cond do %>
          <% match?(%User{}, @current_user) -> %>
            <p style="color: var(--fg-muted); margin-top: 0;">
              {gettext("Connect the Barkpark app on your phone to this workspace as")}
              <strong data-test-id="pair-account">{@current_user.email}</strong>.
            </p>
            {render_stage(assigns)}
          <% @api_token -> %>
            <p role="status" data-test-id="pair-token-only" style="color: var(--fg-muted);">
              {gettext("You are signed in with an API token, which is not an account.")}
              <a href="/login">{gettext("Sign in with your account")}</a>
              {gettext("to pair a device.")}
            </p>
          <% true -> %>
            <p role="status" data-test-id="pair-signed-out" style="color: var(--fg-muted);">
              <a href="/login">{gettext("Sign in with your account")}</a>
              {gettext("to pair a device.")}
            </p>
        <% end %>
      </div>
    </.studio_page_scroll>
    """
  end

  defp render_stage(%{stage: :done} = assigns) do
    ~H"""
    <.bp_card>
      <p role="status" data-test-id="pair-done" style="margin: 0;">
        {gettext("Approved. Go back to the app: it finishes pairing by itself within a few seconds.")}
      </p>
    </.bp_card>
    """
  end

  defp render_stage(%{stage: :confirm} = assigns) do
    ~H"""
    <.bp_card aria-labelledby="pair-confirm-heading">
      <.bp_section_header id="pair-confirm-heading" title={gettext("Approve this device?")}>
        {gettext("Approve only a device you are holding. It gets access to this workspace as you.")}
      </.bp_section_header>
      <p data-test-id="pair-device-name">
        {gettext("Device:")} <strong>{@pairing.device_name}</strong>
      </p>
      <p data-test-id="pair-started" style="color: var(--fg-muted);">
        {gettext("Code started:")} {started_ago(@pairing.started_at)}
      </p>
      <p data-test-id="pair-network" style="color: var(--fg-muted);">
        {gettext("From network:")}
        <%= if @pairing.network do %>
          <code>{@pairing.network}</code>
        <% else %>
          {gettext("unknown")}
        <% end %>
      </p>
      <form id="pair-approve-form" phx-submit="approve">
        <.bp_field_row
          :if={!@mfa_fresh?}
          label={gettext("Current password")}
          for={"pair-password-#{@attempt}"}
          required
        >
          <.bp_input
            id={"pair-password-#{@attempt}"}
            name="password"
            type="password"
            value=""
            autocomplete="current-password"
          />
        </.bp_field_row>
        {render_error(assigns)}
        <button type="submit" class="btn btn-primary" phx-disable-with={gettext("Approving…")}>
          {gettext("Approve")}
        </button>
        <button type="button" class="btn btn-ghost" phx-click="cancel">{gettext("Cancel")}</button>
      </form>
    </.bp_card>
    """
  end

  defp render_stage(assigns) do
    ~H"""
    <.bp_card aria-labelledby="pair-code-heading">
      <.bp_section_header id="pair-code-heading" title={gettext("Enter the code from the app")}>
        {gettext("Open the Barkpark app, choose to pair with a code, and type the code it shows.")}
      </.bp_section_header>
      <form id="pair-code-form" phx-submit="lookup">
        <.bp_field_row label={gettext("Pairing code")} for="pair-code" required>
          <.bp_input
            id="pair-code"
            name="code"
            value=""
            autocomplete="off"
            placeholder={AppPairings.Code.display("ABCDEFGH")}
          />
        </.bp_field_row>
        {render_error(assigns)}
        <button type="submit" class="btn btn-primary">{gettext("Continue")}</button>
      </form>
    </.bp_card>
    """
  end

  defp render_error(assigns) do
    ~H"""
    <p :if={@error} role="alert" data-test-id="pair-error" style="color: var(--destructive); margin: 0 0 12px;">
      {@error}
    </p>
    """
  end
end
