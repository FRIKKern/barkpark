defmodule BarkparkWeb.Plugs.RequireTicketKey do
  @moduledoc """
  The auth gate for the low-trust TICKET-KEY tier (Barkpark Tickets, charter
  Decision 1 + 7). The counterpart of `RequireToken`, but the ONLY plug that
  resolves a `kind == "ticket"` key — via the plugin that owns the tier
  (`Barkpark.Plugins.Registry.verify_ticket_key/1`, the Tickets plugin's
  `verify_ticket_key/1`), never `Auth.verify_token/1` (which fail-closed
  rejects ticket keys). Core never names the Tickets plugin: with it off, every
  key is refused with the 401 below.

  Gates the `:ticket_key` route bucket (the submitter `/v1/tickets` surface).
  On a valid key it assigns `:ticket_key` (the resolved `%ApiToken{}` row) and
  passes through. Otherwise it halts:

    * missing / revoked / expired / wrong-kind key → 401, an envelope
      byte-identical to a missing token (no oracle distinguishes the cases);
    * paused key → 403 with body message "key paused — contact the operator",
      the one deliberately-distinguishable failure (a live identity an operator
      has muted, not destroyed).

  The 401 envelope mirrors `RequireToken` exactly (`Content.Errors.to_envelope`)
  so a rejected ticket key looks like every other unauthorized API call.
  """

  import Plug.Conn

  def init(opts), do: opts

  def call(conn, _opts) do
    with ["Bearer " <> raw_key] <- get_req_header(conn, "authorization"),
         {:ok, key} <- Barkpark.Plugins.Registry.verify_ticket_key(raw_key) do
      # Best-effort, throttled liveness stamp (mirrors RequireToken) — it is
      # what makes `last_used_at` on the operator's key list a real signal
      # ("is Kari's key still in use?"). Never blocks auth.
      _ = Barkpark.Auth.touch_last_used(key)
      assign(conn, :ticket_key, key)
    else
      # One shared emitter → the 403 now carries request_id (+ hint) too; it was
      # the one hand-built branch that dropped it (the 401 already enveloped).
      # The code-keyed default hint for "forbidden" tells the caller to use a
      # write/admin workspace token — advice a ticket-key holder cannot act on
      # and that contradicts the message. The paused key gets its own.
      {:error, :paused} ->
        BarkparkWeb.ErrorResponse.emit_custom(
          conn,
          :forbidden,
          "forbidden",
          "key paused — contact the operator",
          %{},
          "The operator who issued this ticket key has paused it. Ask them to resume it; " <>
            "nothing sent with this key is accepted until then, and your tickets are kept."
        )

      _ ->
        BarkparkWeb.ErrorResponse.emit(conn, {:error, :unauthorized})
    end
  end
end
