defmodule BarkparkWeb.SamlController do
  @moduledoc """
  SAML 2.0 Service-Provider endpoints (era-w3-saml + era-w7 SLO).

  - `GET /v1/auth/saml/:org_slug/start` — SP-initiated: redirect to the org's IdP.
  - `POST /v1/auth/saml/:org_slug/acs` — Assertion Consumer Service: validate the
    signed assertion and match it to a request or check the connection's
    IdP-initiated policy, then provision access and redirect to finish.
  - `GET /v1/auth/saml/:org_slug/finish` — take the validated result once and
    mint a session carrying the NameID and SessionIndex for later SLO.
  - `POST /v1/auth/saml/:org_slug/slo` — IdP-initiated Single Logout: validate
    the IdP's signed LogoutRequest, revoke the sessions it names, and
    front-channel a LogoutResponse back (POST binding).
  """
  use BarkparkWeb, :controller

  alias Barkpark.{Accounts, Audit, Sso}
  alias Barkpark.Sso.{Flow, Saml, SamlConnection}
  alias BarkparkWeb.{Endpoint, ErrorResponse, ReturnTo, SessionIssuer}

  require Logger

  def start(conn, %{"org_slug" => slug} = params) do
    case Saml.connection_for_org_slug(slug) do
      nil ->
        ErrorResponse.emit_custom(
          conn,
          404,
          "not_found",
          "no SAML connection for this organization"
        )

      c ->
        return_to = ReturnTo.safe_path(params["return_to"])
        {url, request_id} = Saml.authn_redirect_url(c, slug, return_to || "")
        binding = new_binding()
        payload = {:crypto.hash(:sha256, binding), return_to || "/studio"}
        sealed = Phoenix.Token.encrypt(conn, "saml-req:" <> request_id, payload, cache: nil)
        :ok = Flow.put_saml_request(slug, request_id, sealed)

        conn
        |> no_store()
        |> Endpoint.put_saml_binding_cookie(binding)
        |> redirect(external: url)
    end
  end

  # `when is_binary(encoded)` belongs on the ACTION HEAD, not on the callee:
  # the :sso_browser pipeline carries no auth plug, so an unauthenticated
  # caller posting `SAMLResponse[]=abc` used to raise FunctionClauseError
  # inside Base.decode64/2 — below the action frame, where Phoenix's
  # ActionClauseError→400 conversion no longer applies (500). Guarded here, a
  # wrong-typed body falls through to the fallback clause below for a clean 400.
  def acs(conn, %{"org_slug" => slug, "SAMLResponse" => encoded}) when is_binary(encoded) do
    c = Saml.connection_for_org_slug(slug)

    with %SamlConnection{} <- c || :no_conn,
         {:ok, xml} <- Base.decode64(encoded),
         {:ok, %{email: email} = subject} <- Saml.consume(c, xml, slug),
         {:ok, {binding, bind_hash, return_to}} <-
           request_binding(conn, c, slug, subject.in_response_to),
         # An EXISTING account is adopted only when this org can vouch for it
         # (a seat in the org, or a verified org domain): the IdP is tenant-
         # controlled and may assert any email (task-6f7cd94ab61cc688).
         {:ok, user} <- Sso.org_login_user(c.organization_id, email) do
      # An admin's seat grant binds first, so its role is the one the seat gets.
      Barkpark.Tenancy.Members.bind_sso_grants(c.organization_id, user.id)
      Sso.jit_provision(c.organization_id, user)

      handle = :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)
      solicited = is_nil(binding)

      payload =
        {user.id, c.id, subject.name_id, subject.session_index, return_to, bind_hash, solicited}

      # NameID can contain an email and SLO needs it verbatim. Seal the
      # context with the handle and keep the per-handle key out of the cache.
      sealed = Phoenix.Token.encrypt(conn, "saml-finish:" <> handle, payload, cache: nil)
      :ok = Flow.put_saml_finish(slug, handle, sealed)

      # Only IdP-initiated sign-in issues a cookie during ACS. The solicited
      # flow checks the cookie from start on the finish GET.
      conn =
        if solicited do
          conn
        else
          conn
          |> Endpoint.put_saml_binding_cookie(binding)
        end

      conn
      |> no_store()
      |> put_status(:see_other)
      |> redirect(to: ~p"/v1/auth/saml/#{slug}/finish?h=#{handle}")
    else
      # Every failed callback lands on the audit trail (era-w8) — a forged or
      # expired assertion used to leave no trace; only successes audited.
      :no_conn ->
        Sso.record_login_failure("saml", slug, :no_connection)

        ErrorResponse.emit_custom(
          conn,
          404,
          "not_found",
          "no SAML connection for this organization"
        )

      :error ->
        Sso.record_login_failure("saml", slug, :invalid_base64)
        ErrorResponse.emit_custom(conn, 400, "malformed", "SAMLResponse is not valid base64")

      {:error, reason} ->
        Sso.record_login_failure("saml", slug, reason)

        # Class-A raw-echo ruling (task arpss-classa-lowsev-hygiene-rulings,
        # site 2) — REDACT. This arm is PRE-AUTH: the caller is not an
        # authenticated Barkpark actor, and the esaml/xmerl term names the
        # EXACT assertion check that failed (audience, recipient, clock,
        # digest) — an oracle a forger can iterate against. The client now gets
        # one fixed coarse class; the full term goes to the server log with the
        # request id, so ops keep every bit of the triage value.
        Logger.warning(
          "SAML ACS rejected an assertion (org_slug=" <>
            slug <> ", request_id=" <> request_id(conn) <> "): " <> inspect(reason)
        )

        assertion_rejected(conn)
    end
  end

  def acs(conn, %{"org_slug" => _}), do: refuse_missing(conn, "SAMLResponse is required")

  def finish(%{private: %{head_request?: true}} = conn, _params),
    do: conn |> no_store() |> assertion_rejected()

  def finish(conn, %{"org_slug" => slug} = params) do
    {name, _opts} = Endpoint.saml_binding_cookie_options()
    conn = fetch_cookies(conn)
    binding = conn.req_cookies[name]

    conn =
      conn
      |> Endpoint.clear_saml_binding_cookie()
      |> no_store()

    handle = params["h"]

    with {:ok, sealed} <- Flow.take_saml_finish(slug, handle),
         {:ok, {user_id, connection_id, name_id, session_index, return_to, bind_hash, solicited}} <-
           unseal_finish(conn, handle, sealed),
         true <- bound?(binding, bind_hash),
         %{id: ^connection_id} = c <- Saml.connection_for_org_slug(slug),
         %Accounts.User{} = user <- Accounts.get_user(user_id) do
      # Check the current policies after JIT and at the point of minting.
      cond do
        SessionIssuer.org_mfa_enrolment_blocked?(user) ->
          SessionIssuer.deny_org_mfa_enrolment(conn, user, "saml", c.organization_id)

        SessionIssuer.auth_method_blocked?(user, "sso") ->
          SessionIssuer.deny_auth_method(conn, user, "sso", "saml")

        true ->
          {:ok, {conn, token}} =
            SessionIssuer.mint_browser_session(conn, user,
              saml_name_id: name_id,
              saml_session_index: session_index,
              saml_org_slug: slug
            )

          Sso.record_login(user, "saml", c.organization_id, %{"solicited" => solicited})

          if browser?(conn) do
            redirect(conn, to: return_to)
          else
            conn
            |> put_status(:created)
            |> json(%{ok: true, token: token, user: %{id: user.id, email: user.email}})
          end
      end
    else
      _ ->
        Sso.record_login_failure("saml", slug, :finish_rejected)
        assertion_rejected(conn)
    end
  end

  @doc """
  IdP-initiated Single Logout (POST binding). The LogoutRequest's XML-dsig is
  verified against the org's pinned IdP cert — an unsigned or foreign-signed
  request revokes nothing. On success the named sessions are revoked and the
  auto-submit LogoutResponse form is returned (the browser posts it back to the
  IdP, completing the front channel).
  """
  # @sobelow_skip — XSS.SendResp (send_resp/3) is a false-positive: the body is
  # `Saml.logout_response_html/2`, an auto-submit SAML POST form emitted by the
  # esaml library (`:esaml_binding.encode_http_post/3`) from the server-signed
  # LogoutResponse and the IdP URL stored on the DB SamlConnection. No request
  # parameter is interpolated into the HTML — `slug` only builds server-side
  # entity/ACS URIs inside `sp_for/2`, never the response body.
  # sobelow_skip ["XSS.SendResp"]
  # `when is_binary(encoded)` on the ACTION HEAD — same reason as acs/2 above:
  # a list-valued `SAMLRequest` raised inside Base.decode64/2, below the action
  # frame, so it surfaced as a 500 instead of a 400.
  def slo(conn, %{"org_slug" => slug, "SAMLRequest" => encoded}) when is_binary(encoded) do
    c = Saml.connection_for_org_slug(slug)

    with %Barkpark.Sso.SamlConnection{} <- c || :no_conn,
         {:ok, xml} <- Base.decode64(encoded),
         {:ok, %{name_id: name_id, session_index: idx}} <-
           Saml.consume_logout_request(c, xml, slug) do
      revoked = Accounts.revoke_saml_sessions(slug, name_id, idx)

      Audit.emit(%{
        category: "auth",
        action: "saml_slo",
        subject: name_id,
        actor_type: "idp",
        metadata: %{
          "organization_id" => c.organization_id,
          "revoked" => revoked,
          "session_index" => idx
        }
      })

      # The :sso_browser pipeline bypasses root.html.heex, so the SLO form's
      # CSP + nonce are plumbed by hand here: a per-request nonce lets esaml's
      # auto-submit <script> run under a strict script-src while any injected
      # inline script is blocked (task-0fc9d55c).
      nonce = BarkparkWeb.CSP.nonce()

      conn
      |> put_resp_content_type("text/html")
      |> put_resp_header("content-security-policy", BarkparkWeb.CSP.sso_policy(nonce))
      |> send_resp(200, Saml.logout_response_html(c, slug, nonce))
    else
      :no_conn ->
        ErrorResponse.emit_custom(
          conn,
          404,
          "not_found",
          "no SAML connection for this organization"
        )

      :error ->
        ErrorResponse.emit_custom(conn, 400, "malformed", "SAMLRequest is not valid base64")

      {:error, reason} ->
        # Same Class-A ruling as acs/2 above (site 2, REDACT): the SLO arm is
        # PRE-AUTH too, so the raw LogoutRequest validation term is logged, not
        # echoed. The caller gets one coarse class.
        Logger.warning(
          "SAML SLO rejected a LogoutRequest (org_slug=" <>
            slug <> ", request_id=" <> request_id(conn) <> "): " <> inspect(reason)
        )

        ErrorResponse.emit_custom(conn, 401, "unauthorized", "SAML LogoutRequest rejected", %{
          reason: "logout_request_invalid"
        })
    end
  end

  def slo(conn, %{"org_slug" => _}), do: refuse_missing(conn, "SAMLRequest is required")

  # Deliberately NOT `ErrorResponse.emit_custom/5` inline in the clause above.
  # The FIRST `slo/2` clause carries an `XSS.SendResp` waiver (the esaml
  # LogoutResponse form it send_resp's), and
  # api/scripts/sobelow-inline-overlap-check.sh rule 4a reds when a sibling
  # clause of an annotated def group calls the same module the annotated clause
  # calls without carrying its own annotation — Sobelow binds a waiver to ONE
  # def. Stamping this clause with an `XSS.SendResp` waiver would be a lie: it
  # cannot produce that finding, it never calls send_resp. Routing through a
  # single-clause private helper keeps the waiver honest and the gate green.
  defp refuse_missing(conn, message),
    do: ErrorResponse.emit_custom(conn, 400, "malformed", message)

  defp assertion_rejected(conn) do
    ErrorResponse.emit_custom(conn, 401, "unauthorized", "SAML assertion rejected", %{
      reason: "assertion_invalid"
    })
  end

  defp request_binding(conn, _connection, slug, request_id) when is_binary(request_id) do
    with {:ok, sealed} <- Flow.take_saml_request(slug, request_id),
         {:ok, {bind_hash, return_to}} <-
           Phoenix.Token.decrypt(conn, "saml-req:" <> request_id, sealed,
             cache: nil,
             max_age: Flow.saml_request_ttl_seconds()
           ) do
      {:ok, {nil, bind_hash, return_to}}
    else
      _ -> {:error, :in_response_to_mismatch}
    end
  end

  defp request_binding(conn, %SamlConnection{allow_idp_initiated: true}, _slug, nil) do
    binding = new_binding()
    return_to = ReturnTo.safe_path(conn.params["RelayState"]) || "/studio"
    {:ok, {binding, :crypto.hash(:sha256, binding), return_to}}
  end

  defp request_binding(_conn, _connection, _slug, nil), do: {:error, :unsolicited_refused}

  defp unseal_finish(conn, handle, sealed) do
    case Phoenix.Token.decrypt(conn, "saml-finish:" <> handle, sealed,
           cache: nil,
           max_age: Flow.saml_finish_ttl_seconds()
         ) do
      # An in-flight handle from the previous release has an ACS-issued cookie.
      # Remove this branch in the release after #36370, once #36370 has been
      # deployed for longer than the 60-second handle TTL.
      {:ok, {_, _, _, _, _, _} = payload} -> {:ok, Tuple.insert_at(payload, 6, false)}
      result -> result
    end
  end

  defp new_binding, do: :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)

  defp bound?(binding, bind_hash) when is_binary(binding) and is_binary(bind_hash),
    do: Plug.Crypto.secure_compare(:crypto.hash(:sha256, binding), bind_hash)

  defp bound?(_, _), do: false

  defp no_store(conn) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header("referrer-policy", "no-referrer")
  end

  # The correlator that makes the redacted 401s triageable: the coarse `reason`
  # the client sees plus this id is enough for ops to find the raw term in the
  # log. Plug.RequestId (endpoint.ex) sets both the header and Logger metadata.
  defp request_id(conn) do
    case get_resp_header(conn, "x-request-id") do
      [id | _] -> id
      _ -> Logger.metadata()[:request_id] || "unknown"
    end
  end

  # A browser's redirect chain advertises text/html. API clients
  # (interop suite, SDKs) don't. Drives the redirect-vs-JSON fork above.
  defp browser?(conn) do
    conn
    |> Plug.Conn.get_req_header("accept")
    |> Enum.any?(&String.contains?(&1, "text/html"))
  end
end
