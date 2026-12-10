defmodule Barkpark.Sso.Saml do
  @moduledoc """
  SAML 2.0 Service-Provider SSO (era-w3-saml). Barkpark is the SP; each org
  configures its IdP (`SamlConnection`). Signature verification and condition
  checks are delegated to the vetted `esaml` library (`esaml_sp:validate_assertion`)
  — never hand-rolled XML-dsig.

    * `authn_redirect_url/3` — SP-initiated: the IdP redirect and AuthnRequest ID.
    * `consume/3` — the ACS: validate the POSTed SAML assertion (signature pinned
      to the IdP cert fingerprint, recipient = our ACS, audience = our entity id),
      then extract the subject email.

  Trust anchor: the IdP's signing cert fingerprint (`sha256:<base64>` of the DER).
  """
  require Record

  Record.defrecordp(:esaml_sp, Record.extract(:esaml_sp, from_lib: "esaml/include/esaml.hrl"))

  Record.defrecordp(
    :esaml_assertion,
    Record.extract(:esaml_assertion, from_lib: "esaml/include/esaml.hrl")
  )

  Record.defrecordp(
    :esaml_subject,
    Record.extract(:esaml_subject, from_lib: "esaml/include/esaml.hrl")
  )

  Record.defrecordp(
    :esaml_logoutreq,
    Record.extract(:esaml_logoutreq, from_lib: "esaml/include/esaml.hrl")
  )

  Record.defrecordp(
    :xmlAttribute,
    Record.extract(:xmlAttribute, from_lib: "xmerl/include/xmerl.hrl")
  )

  Record.defrecordp(:xmlText, Record.extract(:xmlText, from_lib: "xmerl/include/xmerl.hrl"))

  import Ecto.Query, warn: false
  alias Barkpark.Repo
  alias Barkpark.Sso.SamlAssertionReplay
  alias Barkpark.Sso.SamlConnection
  alias Barkpark.Sso.SamlXmlNames
  alias Barkpark.Tenancy.Organization

  @doc "Create a per-org SAML connection."
  @spec create_connection(map()) :: {:ok, SamlConnection.t()} | {:error, Ecto.Changeset.t()}
  def create_connection(attrs),
    do: %SamlConnection{} |> SamlConnection.changeset(attrs) |> Repo.insert()

  @doc "The active SAML connection for an org slug, or nil."
  @spec connection_for_org_slug(String.t()) :: SamlConnection.t() | nil
  def connection_for_org_slug(slug) when is_binary(slug) do
    Repo.one(
      from c in SamlConnection,
        join: o in Organization,
        on: o.id == c.organization_id,
        where: o.slug == ^slug and c.active == true
    )
  end

  @doc "Our SP entity id + ACS (consume) URL for `conn`'s org."
  def entity_id(slug), do: BarkparkWeb.Endpoint.url() <> "/saml/#{slug}/metadata"
  def acs_uri(slug), do: BarkparkWeb.Endpoint.url() <> "/v1/auth/saml/#{slug}/acs"

  @doc """
  The SP-initiated redirect URL to the IdP and the ID of its AuthnRequest.
  The redirect carries the optional `relay_state` in the SAML binding.
  """
  @spec authn_redirect_url(SamlConnection.t(), String.t(), String.t()) ::
          {String.t(), String.t()}
  def authn_redirect_url(%SamlConnection{} = conn, slug, relay_state \\ "") do
    sp = sp_for(conn, slug)
    req = :esaml_sp.generate_authn_request(to_charlist(conn.idp_sso_url), sp)

    [id] = :xmerl_xpath.string(~c"@ID", req)

    url =
      :esaml_binding.encode_http_redirect(
        to_charlist(conn.idp_sso_url),
        req,
        :undefined,
        relay_state
      )
      |> to_string()

    {url, id |> xmlAttribute(:value) |> to_string()}
  end

  @doc """
  Consume a SAML assertion XML string at the ACS: verify the signature against
  the IdP cert fingerprint + validate recipient/audience/conditions (via esaml),
  then return its subject and session context. The signed assertion's
  SubjectConfirmationData supplies `in_response_to` (nil for unsolicited
  responses). `name_id` and `session_index` identify the IdP session for Single
  Logout.
  """
  @spec consume(SamlConnection.t(), String.t(), String.t()) ::
          {:ok,
           %{
             email: String.t(),
             name_id: String.t(),
             session_index: String.t() | nil,
             in_response_to: String.t() | nil
           }}
          | {:error, term()}
  def consume(%SamlConnection{} = conn, xml, slug) when is_binary(xml) do
    sp = sp_for(conn, slug)

    with {:ok, doc} <- parse_untrusted_xml(xml) do
      validate_assertion(doc, sp)
    end
  rescue
    e -> {:error, {:parse_error, Exception.message(e)}}
  end

  defp validate_assertion(doc, sp) do
    # task-223e04ce556b1950: one-time use. esaml calls this hook LAST, after
    # the signature and conditions checks, so only a valid assertion is ever
    # recorded. It hands us a digest of the whole (unsigned) envelope; the key
    # is the signed ASSERTION's digest instead, so re-wrapping cannot make an
    # old assertion look new.
    assertion_key = signed_assertion_digest(doc)

    once = fn assertion, envelope_digest ->
      SamlAssertionReplay.claim(assertion_key || envelope_digest, stale_at(assertion))
    end

    case :esaml_sp.validate_assertion(doc, once, sp) do
      {:ok, assertion} ->
        case subject_email(assertion) do
          nil ->
            {:error, :no_email}

          email ->
            {:ok,
             %{
               email: email,
               name_id: subject_name(assertion),
               session_index: session_index(assertion),
               in_response_to:
                 assertion
                 |> esaml_assertion(:subject)
                 |> esaml_subject(:in_response_to)
                 |> presence()
             }}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  # ── Single Logout (SLO) ─────────────────────────────────────────────────────

  @doc "True when the org's connection has an IdP SLO endpoint configured."
  @spec slo_available?(SamlConnection.t() | nil) :: boolean()
  def slo_available?(%SamlConnection{idp_slo_url: url}), do: is_binary(url) and url != ""
  def slo_available?(_), do: false

  @doc """
  SP-initiated SLO: the redirect URL that carries our `LogoutRequest` to the
  IdP's SLO endpoint, naming the IdP session (`name_id` + `session_index`) the
  Barkpark session was born from.
  """
  @spec sp_logout_redirect_url(SamlConnection.t(), String.t(), String.t(), String.t() | nil) ::
          String.t()
  def sp_logout_redirect_url(%SamlConnection{} = conn, slug, name_id, session_index) do
    sp = sp_for(conn, slug)
    subject = esaml_subject(name: to_charlist(name_id))

    req =
      :esaml_sp.generate_logout_request(
        to_charlist(conn.idp_slo_url),
        to_charlist(session_index || ""),
        subject,
        sp
      )

    :esaml_binding.encode_http_redirect(to_charlist(conn.idp_slo_url), req, :undefined, <<>>)
    |> to_string()
  end

  @doc """
  IdP-initiated SLO: validate the IdP's `LogoutRequest` XML (XML-dsig against
  the pinned cert, via esaml) and return the `{name_id, session_index}` it
  names, so the caller can revoke exactly those sessions.
  """
  @spec consume_logout_request(SamlConnection.t(), String.t(), String.t()) ::
          {:ok, %{name_id: String.t(), session_index: String.t() | nil}} | {:error, term()}
  def consume_logout_request(%SamlConnection{} = conn, xml, slug) when is_binary(xml) do
    sp = sp_for(conn, slug)

    with {:ok, doc} <- parse_untrusted_xml(xml) do
      case :esaml_sp.validate_logout_request(doc, sp) do
        {:ok, req} ->
          {:ok,
           %{
             name_id: req |> esaml_logoutreq(:name) |> to_string(),
             # esaml's decoder never parses SessionIndex (it only generates it),
             # so pull it from the signature-covered doc ourselves. nil = the
             # IdP wants ALL of the subject's sessions gone (SAML profile).
             session_index: logout_request_session_index(doc)
           }}

        {:error, reason} ->
          {:error, reason}
      end
    end
  rescue
    e -> {:error, {:parse_error, Exception.message(e)}}
  end

  defp logout_request_session_index(doc) do
    ns = [{:namespace, [{~c"samlp", :"urn:oasis:names:tc:SAML:2.0:protocol"}]}]

    case :xmerl_xpath.string(~c"/samlp:LogoutRequest/samlp:SessionIndex/text()", doc, ns) do
      [text | _] -> text |> xmlText(:value) |> to_string() |> presence()
      _ -> nil
    end
  end

  @doc """
  The auto-submit HTML that front-channels our signed-status `LogoutResponse`
  back to the IdP's SLO endpoint (POST binding), completing IdP-initiated SLO.

  `nonce` is stamped onto esaml's auto-submit `<script>` (via
  `encode_http_post/4`) so the page survives the `:sso_browser` `script-src`
  set by `SamlController.slo/2`. Pass `<<>>` to omit the nonce (esaml then emits
  a bare `<script>`, for callers with no CSP).
  """
  @spec logout_response_html(SamlConnection.t(), String.t(), binary()) :: binary()
  def logout_response_html(%SamlConnection{} = conn, slug, nonce \\ <<>>) when is_binary(nonce) do
    sp = sp_for(conn, slug)
    resp = :esaml_sp.generate_logout_response(to_charlist(conn.idp_slo_url), :success, sp)
    # arity-4: RelayState = <<>> (unused for SLO), Nonce = the CSP nonce.
    :esaml_binding.encode_http_post(to_charlist(conn.idp_slo_url), resp, <<>>, nonce)
  end

  # ── internals ──────────────────────────────────────────────────────────────

  # EEF-CVE-2026-28809 (esaml XXE, no fixed Hex release): the SAMLResponse /
  # SAMLRequest body is attacker-controlled and is parsed HERE, before esaml
  # checks any signature. A SAML protocol message never carries a DTD, so any
  # `<!DOCTYPE` is refused before xmerl sees the bytes: no DTD means no entity
  # declarations, so neither XXE (`<!ENTITY x SYSTEM "file:…">`) nor
  # billion-laughs can start. Below it, defence in depth: entities off
  # explicitly (the OTP 27+ default, pinned so a runtime default can never turn
  # it back on) and a fetch_fun that refuses every external fetch. xmerl
  # reports a fatal parse error as an EXIT, which `rescue` does not catch; it
  # becomes an error tuple so the caller refuses (401) instead of crashing the
  # request (500).
  #
  # Before xmerl runs, two more refusals. A message over @max_xml_bytes is
  # refused. `SamlXmlNames.check/1` refuses any element, attribute or namespace
  # name outside the SAML, dsig, xenc and XML Schema vocabulary, because xmerl
  # stores those names as atoms.
  @doctype_re ~r/<!DOCTYPE/i

  # A signed Entra or Okta response with a large group claim is tens of KB.
  @max_xml_bytes 256 * 1024

  @doc false
  @spec parse_untrusted_xml(binary()) :: {:ok, tuple()} | {:error, term()}
  def parse_untrusted_xml(xml) when is_binary(xml) do
    cond do
      byte_size(xml) > @max_xml_bytes ->
        {:error, :xml_too_large}

      Regex.match?(@doctype_re, xml) ->
        {:error, :doctype_not_permitted}

      true ->
        with :ok <- SamlXmlNames.check(xml), do: scan_xml(xml)
    end
  catch
    :exit, reason -> {:error, {:parse_error, inspect(reason, limit: 20)}}
  end

  defp scan_xml(xml) do
    {doc, _rest} =
      :xmerl_scan.string(to_charlist(xml),
        namespace_conformant: true,
        allow_entities: false,
        fetch_fun: fn _uri, _state -> {:error, :external_fetch_not_permitted} end,
        quiet: true
      )

    {:ok, doc}
  end

  defp sp_for(conn, slug) do
    fp = cert_fingerprint(conn.idp_cert_pem)

    :esaml_sp.setup(
      esaml_sp(
        metadata_uri: to_charlist(entity_id(slug)),
        consume_uri: to_charlist(acs_uri(slug)),
        trusted_fingerprints: [to_charlist(fp)],
        idp_signs_assertions: true,
        idp_signs_envelopes: false,
        # SLO: an inbound LogoutRequest MUST carry a valid XML-dsig from the
        # pinned IdP cert — an unsigned logout would let anyone kill sessions.
        idp_signs_logout_requests: true
      )
    )
  end

  # NameID if it's an email, else an email-ish SAML attribute.
  defp subject_email(assertion) do
    name = subject_name(assertion)
    attrs = esaml_assertion(assertion, :attributes)

    cond do
      String.contains?(name, "@") -> name
      email = attr(attrs, [:email, :emailaddress, :mail]) -> email
      true -> nil
    end
  end

  # The raw NameID — the subject handle a LogoutRequest names.
  defp subject_name(assertion) do
    assertion |> esaml_assertion(:subject) |> esaml_subject(:name) |> to_string()
  end

  # The IdP's SessionIndex from the AuthnStatement (esaml surfaces it in the
  # assertion's authn proplist), or nil when the IdP sent none.
  defp session_index(assertion) do
    case :proplists.get_value(:session_index, esaml_assertion(assertion, :authn)) do
      :undefined -> nil
      v -> to_string(v)
    end
  end

  defp presence(v) do
    case to_string(v) do
      "" -> nil
      s -> s
    end
  end

  defp attr(attrs, keys) do
    Enum.find_value(keys, fn k ->
      case :proplists.get_value(k, attrs) do
        :undefined -> nil
        v when is_list(v) -> to_string(v)
        _ -> nil
      end
    end)
  end

  # "sha256:<base64(sha256(DER cert))>" — the format esaml's trusted_fingerprints
  # matches against the signer cert.
  # The digest of the ONE signed assertion esaml validates (it takes exactly
  # `/samlp:Response/saml:Assertion`). `xmerl_dsig:digest/1` strips the
  # Signature and canonicalises, so this is the signed content's digest. `nil`
  # when there is no plain assertion (esaml refuses that shape itself); the
  # hook then falls back to esaml's envelope digest.
  defp signed_assertion_digest(doc) do
    ns = [
      {~c"samlp", :"urn:oasis:names:tc:SAML:2.0:protocol"},
      {~c"saml", :"urn:oasis:names:tc:SAML:2.0:assertion"}
    ]

    case :xmerl_xpath.string(~c"/samlp:Response/saml:Assertion", doc, namespace: ns) do
      [assertion] -> :xmerl_dsig.digest(assertion)
      _ -> nil
    end
  rescue
    _ -> nil
  end

  # esaml's stale time (gregorian seconds: the earliest NotOnOrAfter, else
  # IssueInstant + 5 min) as a UTC DateTime: how long the replay row must live.
  defp stale_at(assertion) do
    (:esaml.stale_time(assertion) - 62_167_219_200)
    |> DateTime.from_unix!()
    |> DateTime.add(0, :microsecond)
  end

  @spec cert_fingerprint(String.t()) :: String.t()
  def cert_fingerprint(pem) do
    der =
      pem
      |> :public_key.pem_decode()
      |> Enum.find_value(fn
        {:Certificate, der, _} -> der
        _ -> nil
      end)

    "sha256:" <> Base.encode64(:crypto.hash(:sha256, der))
  end
end
