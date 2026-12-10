defmodule BarkparkWeb.SamlControllerTest do
  @moduledoc "SAML service-provider routes for sign-in, provisioning, and logout."
  use BarkparkWeb.ConnCase, async: false

  # TOTP codes come from the window-stable helper ONLY — a code minted inline
  # can expire in the gap before the server validates it (honest-gates S1).
  import Barkpark.TotpTestHelper

  alias Barkpark.{Accounts, Auth, Repo, Tenancy}
  alias Barkpark.Sso.{Flow, Saml}
  alias Barkpark.Tenancy.Membership
  alias BarkparkWeb.{Endpoint, SamlFixtures}
  import BarkparkWeb.BrowserTokenSessionFixtures
  import BarkparkWeb.SamlFixtures, only: [idp: 0]
  import Ecto.Query

  @slug "samlctrl"

  defp follow_finish(acs), do: get(recycle_scoped(acs), redirected_to(acs, 303))

  defp finish(path, cookie), do: cookie |> finish_conn() |> get(path)

  defp finish_conn(nil), do: scoped_conn()
  defp finish_conn({name, value}), do: put_req_cookie(scoped_conn(), name, value)

  defp binding_cookie(conn) do
    {name, _opts} = Endpoint.saml_binding_cookie_options()
    {name, conn.resp_cookies[name].value}
  end

  defp begin_saml(conn, params \\ %{}) do
    start = get(conn, "/v1/auth/saml/#{@slug}/start", params)
    request_id = start |> redirected_to(302) |> SamlFixtures.authn_request_id()
    {start, request_id}
  end

  defp request_query(request_id) do
    hash = :crypto.hash(:sha256, request_id)
    provider = "saml-req:" <> @slug
    from(f in Flow, where: f.state_hash == ^hash and f.provider == ^provider)
  end

  defp assert_binding_header(conn, {name, value}, max_age) do
    prefix = name <> "="

    assert [header] =
             Enum.filter(get_resp_header(conn, "set-cookie"), &String.starts_with?(&1, prefix))

    assert [name_value | attrs] = String.split(header, "; ")
    assert name_value == prefix <> value
    {expires, attrs} = Enum.split_with(attrs, &String.starts_with?(&1, "expires="))
    assert [_] = expires

    expected = ["path=/", "HttpOnly", "SameSite=Lax", "max-age=#{max_age}"]
    expected = if String.starts_with?(name, "__Host-"), do: ["secure" | expected], else: expected
    assert Enum.sort(attrs) == Enum.sort(expected)
  end

  defp assert_binding_cleared(conn) do
    {name, _opts} = Endpoint.saml_binding_cookie_options()
    assert_binding_header(conn, {name, ""}, 0)
  end

  defp set_session_secure(secure) do
    prior = Application.fetch_env(:barkpark, :session_secure)
    Application.put_env(:barkpark, :session_secure, secure)

    on_exit(fn ->
      case prior do
        {:ok, value} -> Application.put_env(:barkpark, :session_secure, value)
        :error -> Application.delete_env(:barkpark, :session_secure)
      end
    end)
  end

  defp finish_query(path) do
    %{"h" => handle} = path |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
    hash = :crypto.hash(:sha256, handle)
    from(f in Flow, where: f.state_hash == ^hash)
  end

  defp navigation(conn, site) do
    conn
    |> put_req_header("accept", "text/html")
    |> put_req_header("sec-fetch-site", site)
    |> put_req_header("sec-fetch-mode", "navigate")
    |> put_req_header("sec-fetch-dest", "document")
  end

  defp signed_response(email, key, cert_der, opts \\ []),
    do: SamlFixtures.signed_response(@slug, email, key, cert_der, opts)

  defp setup_conn(cert_pem, extra \\ %{}, slug \\ @slug),
    do: SamlFixtures.setup_connection(slug, cert_pem, extra)

  # Build + sign an IdP LogoutRequest for the SLO endpoint.
  defp signed_logout_request(name_id, key, cert_der, opts) do
    now = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()

    idx =
      case Keyword.get(opts, :session_index) do
        nil -> ""
        i -> "<samlp:SessionIndex>#{i}</samlp:SessionIndex>"
      end

    xml = """
    <samlp:LogoutRequest xmlns:samlp="urn:oasis:names:tc:SAML:2.0:protocol" xmlns:saml="urn:oasis:names:tc:SAML:2.0:assertion" Version="2.0" ID="_lr1" IssueInstant="#{now}">
      <saml:Issuer>https://idp.example.com/entity</saml:Issuer>
      <saml:NameID>#{name_id}</saml:NameID>
      #{idx}
    </samlp:LogoutRequest>
    """

    {elem, _} = :xmerl_scan.string(to_charlist(xml), namespace_conformant: true)
    signed = :xmerl_dsig.sign(elem, key, cert_der)

    :xmerl.export([signed], :xmerl_xml)
    |> to_string()
    |> String.replace(~r/^<\?xml[^>]*\?>/, "")
    |> Base.encode64()
  end

  describe "return_to from the /login page (task-9963609c3ef5276f)" do
    test "start carries a same-origin return_to as the RelayState", %{conn: conn} do
      i = idp()
      setup_conn(i.cert_pem)

      location =
        conn
        |> get("/v1/auth/saml/#{@slug}/start?return_to=%2Fw%2Fpensum%2Fstudio")
        |> redirected_to(302)

      assert location =~ "https://idp.example.com/sso?"
      query = location |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
      assert query["RelayState"] == "/w/pensum/studio"
    end

    test "start sends no RelayState for an off-site return_to", %{conn: conn} do
      i = idp()
      setup_conn(i.cert_pem)

      location =
        conn
        |> get("/v1/auth/saml/#{@slug}/start?return_to=https%3A%2F%2Fevil.example%2F")
        |> redirected_to(302)

      query = location |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
      assert query["RelayState"] in [nil, ""]
    end

    test "a browser ACS lands on a same-origin RelayState path", %{conn: conn} do
      i = idp()
      setup_conn(i.cert_pem, %{allow_idp_initiated: true})

      landed =
        conn
        |> put_req_header("accept", "text/html")
        |> post("/v1/auth/saml/#{@slug}/acs", %{
          "SAMLResponse" => signed_response("relay@samlctrl.com", i.key, i.cert_der),
          "RelayState" => "/w/pensum/studio"
        })
        |> follow_finish()

      assert redirected_to(landed, 302) == "/w/pensum/studio"
    end

    test "a browser ACS ignores an off-site RelayState", %{conn: conn} do
      i = idp()
      setup_conn(i.cert_pem, %{allow_idp_initiated: true})

      offsite =
        conn
        |> put_req_header("accept", "text/html")
        |> post("/v1/auth/saml/#{@slug}/acs", %{
          "SAMLResponse" => signed_response("relay2@samlctrl.com", i.key, i.cert_der),
          "RelayState" => "//evil.example/"
        })
        |> follow_finish()

      assert redirected_to(offsite, 302) == "/studio"
    end
  end

  describe "AuthnRequest correlation" do
    setup do
      idp = idp()
      setup_conn(idp.cert_pem, %{allow_idp_initiated: false})
      %{idp: idp, email: "request@samlctrl.com"}
    end

    test "a matching signed request ID uses the cookie from start", %{
      conn: conn,
      idp: i,
      email: email
    } do
      {start, request_id} = begin_saml(conn)
      assert request_id != ""
      flow = request_query(request_id)
      assert %{expires_at: expires_at, inserted_at: inserted_at} = Repo.one!(flow)
      assert DateTime.diff(expires_at, inserted_at, :millisecond) in 299_000..300_000

      # Model the cross-site POST without the Lax cookie.
      acs = post_saml(scoped_conn(), i, email, in_response_to: request_id)

      refute Repo.exists?(flow)
      assert get_resp_header(acs, "set-cookie") == []
      body = acs |> redirected_to(303) |> finish(binding_cookie(start)) |> json_response(201)
      assert body["user"]["email"] == email
      assert Accounts.verify_user_session_token(body["token"])
      assert_solicited_audit(true)
    end

    test "an unknown ID is refused with IdP-initiated sign-in enabled", %{
      conn: conn,
      idp: i,
      email: email
    } do
      connection = Saml.connection_for_org_slug(@slug)
      connection |> Ecto.Changeset.change(allow_idp_initiated: true) |> Repo.update!()

      acs = post_saml(conn, i, email, in_response_to: "_unknown")

      assert_acs_refused(acs, email, "in_response_to_mismatch")
    end

    test "a pending request still requires InResponseTo when the switch is off", %{
      conn: conn,
      idp: i,
      email: email
    } do
      {start, request_id} = begin_saml(conn)

      acs = post_saml(recycle_scoped(start), i, email)

      assert_acs_refused(acs, email, "unsolicited_refused")
      assert Repo.exists?(request_query(request_id))
    end

    test "a used request ID is refused for a second assertion", %{
      conn: conn,
      idp: i,
      email: email
    } do
      {_start, request_id} = begin_saml(conn)

      first = post_saml(scoped_conn(), i, "first@samlctrl.com", in_response_to: request_id)

      assert redirected_to(first, 303)

      second = post_saml(scoped_conn(), i, email, in_response_to: request_id)

      assert_acs_refused(second, email, "in_response_to_mismatch")
    end

    test "an expired request row is refused", %{conn: conn, idp: i, email: email} do
      {_start, request_id} = begin_saml(conn)

      assert {1, _} =
               Repo.update_all(request_query(request_id),
                 set: [expires_at: DateTime.add(DateTime.utc_now(), -1)]
               )

      acs = post_saml(scoped_conn(), i, email, in_response_to: request_id)

      assert_acs_refused(acs, email, "in_response_to_mismatch")
    end

    test "request IDs are scoped to the connection slug", %{conn: conn, idp: i, email: email} do
      other = "other-saml-request"
      setup_conn(i.cert_pem, %{}, other)
      {_start, request_id} = begin_saml(conn)

      acs =
        post(scoped_conn(), "/v1/auth/saml/#{other}/acs", %{
          "SAMLResponse" =>
            SamlFixtures.signed_response(other, email, i.key, i.cert_der,
              in_response_to: request_id
            )
        })

      assert_acs_refused(acs, email, "in_response_to_mismatch", other)
      assert Repo.exists?(request_query(request_id))
    end

    test "finish refuses a solicited response in a different browser", %{
      conn: conn,
      idp: i,
      email: email
    } do
      {_start, request_id} = begin_saml(conn)

      acs = post_saml(scoped_conn(), i, email, in_response_to: request_id)

      assert get_resp_header(acs, "set-cookie") == []
      acs |> follow_finish() |> assert_finish_refused()
      assert_finish_failure_audited()
    end

    test "a solicited response uses the return_to from start", %{conn: conn, idp: i, email: email} do
      {start, request_id} = begin_saml(conn, %{"return_to" => "/w/pensum/studio"})

      acs =
        post(scoped_conn(), "/v1/auth/saml/#{@slug}/acs", %{
          "SAMLResponse" => signed_response(email, i.key, i.cert_der, in_response_to: request_id),
          "RelayState" => "/studio"
        })

      landed =
        start
        |> recycle_scoped()
        |> put_req_header("accept", "text/html")
        |> get(redirected_to(acs, 303))

      assert redirected_to(landed, 302) == "/w/pensum/studio"
    end

    test "IdP-initiated sign-in is refused by default", %{conn: conn, idp: i, email: email} do
      acs = post_saml(conn, i, email)

      assert_acs_refused(acs, email, "unsolicited_refused")
    end

    test "IdP-initiated sign-in has a binding cookie and audit flag when enabled", %{
      conn: conn,
      idp: i,
      email: email
    } do
      connection = Saml.connection_for_org_slug(@slug)
      connection |> Ecto.Changeset.change(allow_idp_initiated: true) |> Repo.update!()

      acs = post_saml(conn, i, email)

      assert_binding_header(acs, binding_cookie(acs), 300)
      assert %{"user" => %{"email" => ^email}} = acs |> follow_finish() |> json_response(201)
      assert_solicited_audit(false)
    end
  end

  defp post_saml(conn, idp, email, opts \\ []) do
    post(conn, "/v1/auth/saml/#{@slug}/acs", %{
      "SAMLResponse" => signed_response(email, idp.key, idp.cert_der, opts)
    })
  end

  defp assert_acs_refused(conn, email, reason, slug \\ @slug) do
    assert json_response(conn, 401)["error"]["details"]["reason"] == "assertion_invalid"
    assert get_resp_header(conn, "set-cookie") == []
    refute Accounts.get_user_by_email(email)

    assert %{metadata: %{"provider" => "saml", "reason" => ^reason}} =
             Repo.get_by!(Barkpark.Audit.Event, action: "sso_login_failed", subject: slug)
  end

  defp assert_solicited_audit(solicited) do
    assert %{metadata: %{"provider" => "saml", "solicited" => ^solicited}} =
             Repo.get_by!(Barkpark.Audit.Event, action: "sso_login")
  end

  test "ACS validates the signed response and provisions access, then finish mints", %{conn: conn} do
    i = idp()
    {_org, ws} = setup_conn(i.cert_pem, %{allow_idp_initiated: true})
    saml_response = signed_response("newhire@samlctrl.com", i.key, i.cert_der)

    body =
      conn
      |> post("/v1/auth/saml/#{@slug}/acs", %{"SAMLResponse" => saml_response})
      |> follow_finish()
      |> json_response(201)

    assert body["user"]["email"] == "newhire@samlctrl.com"
    assert body["token"]
    assert Accounts.verify_user_session_token(body["token"])

    user = Accounts.get_user_by_email("newhire@samlctrl.com")
    # JIT membership in the org's workspace
    assert Repo.exists?(
             from m in Membership,
               where:
                 m.principal_type == "user" and m.principal_id == ^user.id and
                   m.workspace_id == ^ws.id
           )
  end

  test "SAML finish revokes the old API token session after the Strict cookie bounce", %{
    conn: conn
  } do
    {browser, token_session} = sign_in_with_browser_token(conn)
    i = idp()
    setup_conn(i.cert_pem, %{allow_idp_initiated: true})
    email = "switch@samlctrl.com"

    acs =
      scoped_conn()
      |> navigation("cross-site")
      |> post("/v1/auth/saml/#{@slug}/acs", %{
        "SAMLResponse" => signed_response(email, i.key, i.cert_der)
      })

    assert path = redirected_to(acs, 303)
    assert path =~ "/v1/auth/saml/#{@slug}/finish?h="
    {name, value} = cookie = binding_cookie(acs)
    assert [_] = get_resp_header(acs, "set-cookie")
    assert_binding_header(acs, cookie, 300)
    assert {:ok, _, _} = Auth.verify_token_session(token_session)

    bounced = cookie |> finish_conn() |> navigation("cross-site") |> get(path)
    assert html_response(bounced, 200) =~ "location.replace(location.href)"
    assert get_resp_header(bounced, "set-cookie") == []
    assert {:ok, _, _} = Auth.verify_token_session(token_session)

    assert Repo.exists?(finish_query(path))

    signed_in = browser |> put_req_cookie(name, value) |> navigation("same-origin") |> get(path)
    assert redirected_to(signed_in, 302) == "/studio"
    assert_binding_cleared(signed_in)
    assert_browser_signed_in_as_user(signed_in, token_session, email)
  end

  defmodule BrowserProbe do
    @moduledoc false
    @behaviour Plug
    import Plug.Conn

    @slug "samlctrl"

    @impl true
    def init(owner), do: owner

    @impl true
    def call(%{host: "127.0.0.1", request_path: "/test-idp"} = conn, {_owner, idp}) do
      params = fetch_query_params(conn).query_params

      {subject, opts} =
        case params do
          %{"initiated" => "1"} ->
            {Ecto.UUID.generate(), []}

          _ ->
            request_id = SamlFixtures.request_id(params)
            {request_id, [in_response_to: request_id]}
        end

      assertion =
        SamlFixtures.signed_response(
          @slug,
          "#{subject}@samlctrl.com",
          idp.key,
          idp.cert_der,
          opts
        )

      acs = "https://localhost:#{conn.port}/v1/auth/saml/#{@slug}/acs"

      conn
      |> put_resp_content_type("text/html")
      |> send_resp(200, """
      <!doctype html>
      <form method="post" action="#{acs}">
        <input type="hidden" name="SAMLResponse" value="#{assertion}">
        <button>Continue</button>
      </form>
      """)
    end

    def call(conn, {owner, _idp}) do
      name = "__Host-bp_saml_bind"
      bound? = Map.has_key?(fetch_cookies(conn).req_cookies, name)
      site = get_req_header(conn, "sec-fetch-site")
      path = conn.request_path

      conn
      |> register_before_send(fn resp ->
        attrs = Map.take(resp.resp_cookies[name] || %{}, [:same_site, :max_age])
        send(owner, {:browser_response, path, conn.method, resp.status, site, bound?, attrs})
        resp
      end)
      |> BarkparkWeb.Endpoint.call([])
    end
  end

  unless System.get_env("BP_SAML_BROWSER_TEST") == "1" do
    @tag skip: "Set BP_SAML_BROWSER_TEST=1 and install Playwright and its three browsers"
  end

  @tag :saml_browser
  @tag timeout: 180_000
  @tag ownership_timeout: 180_000
  @tag :tmp_dir
  test "a cross-site ACS form carries the Lax binding through the bounce", %{tmp_dir: dir} do
    set_session_secure(true)
    i = idp()
    keyfile = Path.join(dir, "key.pem")
    certfile = Path.join(dir, "cert.pem")

    assert {_, 0} =
             System.cmd(
               "openssl",
               [
                 "req",
                 "-x509",
                 "-newkey",
                 "rsa:2048",
                 "-nodes",
                 "-days",
                 "1",
                 "-subj",
                 "/CN=localhost",
                 "-keyout",
                 keyfile,
                 "-out",
                 certfile
               ],
               stderr_to_stdout: true
             )

    server =
      start_supervised!(
        {Bandit,
         plug: {BrowserProbe, {self(), i}},
         scheme: :https,
         ip: :loopback,
         port: 0,
         keyfile: keyfile,
         certfile: certfile}
      )

    assert {:ok, {_, port}} = ThousandIsland.listener_info(server)

    setup_conn(i.cert_pem, %{
      idp_sso_url: "https://127.0.0.1:#{port}/test-idp",
      allow_idp_initiated: true
    })

    start_path = "/v1/auth/saml/#{@slug}/start"
    acs_path = "/v1/auth/saml/#{@slug}/acs"
    finish_path = "/v1/auth/saml/#{@slug}/finish"
    script = Path.expand("../../support/saml_finish_browser.mjs", __DIR__)

    {output, status} =
      System.cmd("node", [script, "https://localhost:#{port}", start_path, acs_path],
        stderr_to_stdout: true
      )

    assert status == 0, output

    binding_attrs = %{same_site: "Lax", max_age: 300}
    cleared_attrs = %{same_site: "Lax", max_age: 0}

    for _ <- 1..3 do
      assert_receive {:browser_response, ^start_path, "GET", 302, _, false, ^binding_attrs}

      for acs_attrs <- [%{}, binding_attrs] do
        assert_receive {:browser_response, ^acs_path, "POST", 303, ["cross-site"], false,
                        ^acs_attrs}

        assert_receive {:browser_response, ^finish_path, "GET", 200, ["cross-site"], _, %{}}

        assert_receive {:browser_response, ^finish_path, "GET", 302, ["same-origin"], true,
                        ^cleared_attrs}
      end
    end

    IO.write(output)
  end

  describe "finish handles" do
    setup %{conn: conn} do
      set_session_secure(true)
      i = idp()
      setup_conn(i.cert_pem, %{allow_idp_initiated: true})
      email = "finish@samlctrl.com"
      name_id = "saml-finish-test-subject"

      acs =
        post(conn, "/v1/auth/saml/#{@slug}/acs", %{
          "SAMLResponse" => signed_response(email, i.key, i.cert_der, name_id: name_id)
        })

      %{
        path: redirected_to(acs, 303),
        cookie: binding_cookie(acs),
        acs: acs,
        idp: i,
        email: email,
        name_id: name_id
      }
    end

    test "HTTPS restricts the binding cookie and stores no plaintext binding or identity", %{
      path: path,
      cookie: {"__Host-bp_saml_bind", value} = cookie,
      acs: acs,
      email: email,
      name_id: name_id
    } do
      assert {:ok, <<_::256>>} = Base.url_decode64(value, padding: false)
      assert [_] = get_resp_header(acs, "set-cookie")
      assert_binding_header(acs, cookie, 300)

      flow = finish_query(path)
      columns = Repo.one!(from(f in flow, select: fragment("row_to_json(?)::text", f)))
      assert :binary.match(columns, [name_id, email, value]) == :nomatch

      conn = finish(path, cookie)
      assert %{"user" => %{"email" => ^email}} = json_response(conn, 201)
      assert_binding_cleared(conn)
    end

    test "a missing cookie burns the handle", %{path: path, cookie: cookie} do
      assert_finish_refused(finish(path, nil))
      refute Repo.exists?(finish_query(path))
      assert_finish_refused(finish(path, cookie))
    end

    test "a wrong cookie is refused and audited", %{path: path, cookie: {name, _}} do
      assert_finish_refused(finish(path, {name, "wrong-value"}))
      refute Repo.exists?(finish_query(path))
      assert_finish_failure_audited()
    end

    test "a cookie from another flow cannot redeem the handle", %{
      path: path,
      cookie: cookie,
      idp: i
    } do
      second =
        post(scoped_conn(), "/v1/auth/saml/#{@slug}/acs", %{
          "SAMLResponse" => signed_response("second@samlctrl.com", i.key, i.cert_der)
        })

      second_path = redirected_to(second, 303)
      second_cookie = binding_cookie(second)
      refute second_cookie == cookie
      assert_finish_refused(finish(second_path, cookie))
      assert_finish_refused(finish(second_path, second_cookie))
      assert json_response(finish(path, cookie), 201)
    end

    test "a used handle is refused", %{path: path, cookie: cookie} do
      assert json_response(finish(path, cookie), 201)
      assert_finish_refused(finish(path, cookie))
    end

    test "a finish payload issued before cookie binding is refused", %{path: path, cookie: cookie} do
      flow = truncate_finish_payload(path, 5)
      assert_finish_refused(finish(path, cookie))
      refute Repo.exists?(flow)
    end

    test "a six-element finish payload is accepted with its cookie", %{path: path, cookie: cookie} do
      truncate_finish_payload(path, 6)
      assert json_response(finish(path, cookie), 201)
    end

    test "a six-element finish payload is refused without its cookie", %{path: path} do
      flow = truncate_finish_payload(path, 6)
      assert_finish_refused(finish(path, nil))
      refute Repo.exists?(flow)
    end

    defp truncate_finish_payload(path, size) do
      %{"h" => handle} = path |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
      salt = "saml-finish:" <> handle
      flow = finish_query(path)
      sealed = Repo.one!(from(f in flow, select: f.saml_finish))

      assert {:ok, {_, _, _, _, _, _, _} = payload} =
               Phoenix.Token.decrypt(Endpoint, salt, sealed, cache: nil)

      legacy_payload = payload |> Tuple.to_list() |> Enum.take(size) |> List.to_tuple()
      legacy = Phoenix.Token.encrypt(Endpoint, salt, legacy_payload, cache: nil)
      assert {1, _} = Repo.update_all(flow, set: [saml_finish: legacy])
      flow
    end

    test "an expired handle is refused", %{path: path, cookie: cookie} do
      flow = finish_query(path)
      assert %{expires_at: expires_at, inserted_at: inserted_at} = Repo.one!(flow)
      assert DateTime.diff(expires_at, inserted_at, :millisecond) in 59_000..60_000

      assert {1, _} =
               Repo.update_all(flow, set: [expires_at: DateTime.add(DateTime.utc_now(), -1)])

      assert_finish_refused(finish(path, cookie))
    end

    test "another slug cannot use the handle", %{path: path, cookie: cookie, idp: i} do
      setup_conn(i.cert_pem, %{}, "other-saml")
      assert_finish_refused(finish(String.replace(path, "/#{@slug}/", "/other-saml/"), cookie))
      assert json_response(finish(path, cookie), 201)
    end

    test "an unknown handle is refused and audited", %{cookie: cookie} do
      assert_finish_refused(finish("/v1/auth/saml/#{@slug}/finish?h=unknown", cookie))
      assert_finish_failure_audited()
    end

    test "a handle issued before the connection was replaced is refused", %{
      path: path,
      cookie: cookie
    } do
      connection = Saml.connection_for_org_slug(@slug)
      Repo.delete!(connection)

      attrs =
        Map.take(connection, [:organization_id, :idp_entity_id, :idp_sso_url, :idp_cert_pem])

      assert {:ok, replacement} = Saml.create_connection(attrs)
      assert replacement.id != connection.id

      assert_finish_refused(finish(path, cookie))
    end

    test "HEAD leaves the handle and cookie available", %{path: path, cookie: cookie} do
      head = cookie |> finish_conn() |> head(path)
      assert head.status == 401
      assert get_resp_header(head, "set-cookie") == []
      assert json_response(finish(path, cookie), 201)
    end
  end

  test "plain HTTP sets and clears a binding cookie without the secure prefix or flag", %{
    conn: conn
  } do
    set_session_secure(false)
    i = idp()
    setup_conn(i.cert_pem, %{allow_idp_initiated: true})

    acs =
      post(conn, "/v1/auth/saml/#{@slug}/acs", %{
        "SAMLResponse" => signed_response("plain@samlctrl.com", i.key, i.cert_der)
      })

    assert {"bp_saml_bind", _} = cookie = binding_cookie(acs)
    assert [_] = get_resp_header(acs, "set-cookie")
    assert_binding_header(acs, cookie, 300)
    conn = finish(redirected_to(acs, 303), cookie)
    assert json_response(conn, 201)
    assert_binding_cleared(conn)
  end

  defp assert_finish_failure_audited do
    assert %{metadata: %{"provider" => "saml", "reason" => "finish_rejected"}} =
             Repo.get_by!(Barkpark.Audit.Event, action: "sso_login_failed", subject: @slug)
  end

  defp assert_finish_refused(conn) do
    assert %{
             "error" => %{
               "code" => "unauthorized",
               "message" => "SAML assertion rejected",
               "details" => %{"reason" => "assertion_invalid"}
             }
           } = json_response(conn, 401)

    refute get_session(conn, "user_session")
    assert_binding_cleared(conn)
  end

  # task-6f7cd94ab61cc688: an org's IdP is tenant-controlled and can assert
  # ANY email. Before this, the ACS signed the caller in as whatever existing
  # account held that email: another org's user, or an instance operator.
  describe "an existing account the org cannot vouch for" do
    test "is refused and gets no session or seat", %{conn: conn} do
      i = idp()
      {_org, ws} = setup_conn(i.cert_pem, %{allow_idp_initiated: true})

      {:ok, victim} =
        Accounts.register_user(%{
          email: "victim@elsewhere.example",
          password: "correct-horse-battery"
        })

      resp =
        post(conn, "/v1/auth/saml/#{@slug}/acs", %{
          "SAMLResponse" => signed_response("victim@elsewhere.example", i.key, i.cert_der)
        })

      assert resp.status == 401
      refute Repo.exists?(from s in Barkpark.Accounts.UserSession, where: s.user_id == ^victim.id)
      refute Tenancy.Auth.membership(victim, ws.id)
    end
  end

  describe "org-require-MFA at SAML finish (era-w8-sso-mfa-binding)" do
    test "a governed factor-less user is refused a session (JSON caller)", %{conn: conn} do
      i = idp()
      {org, _ws} = setup_conn(i.cert_pem, %{allow_idp_initiated: true})
      {:ok, _} = Tenancy.set_organization_require_mfa(org.id, true)

      resp =
        post(conn, "/v1/auth/saml/#{@slug}/acs", %{
          "SAMLResponse" => signed_response("governed@samlctrl.com", i.key, i.cert_der)
        })
        |> follow_finish()

      body = json_response(resp, 403)
      assert_binding_cleared(resp)
      assert body["error"]["code"] == "mfa_enrolment_required"
      refute body["token"]

      # Fail closed: the account was JIT-provisioned but NO session exists.
      user = Accounts.get_user_by_email("governed@samlctrl.com")
      assert user

      refute Repo.exists?(from s in Barkpark.Accounts.UserSession, where: s.user_id == ^user.id)

      # The block is on the audit trail.
      assert Repo.exists?(
               from e in Barkpark.Audit.Event,
                 where: e.action == "mfa_enrolment_required" and e.subject == ^user.id
             )
    end

    test "a governed factor-less BROWSER is routed to /login, never Studio", %{conn: conn} do
      i = idp()
      {org, _ws} = setup_conn(i.cert_pem, %{allow_idp_initiated: true})
      {:ok, _} = Tenancy.set_organization_require_mfa(org.id, true)

      conn =
        conn
        |> put_req_header("accept", "text/html")
        |> post("/v1/auth/saml/#{@slug}/acs", %{
          "SAMLResponse" => signed_response("browser-gov@samlctrl.com", i.key, i.cert_der)
        })
        |> follow_finish()

      assert redirected_to(conn) == "/login"
      assert_binding_cleared(conn)
      refute get_session(conn, "user_session")
    end

    test "a governed user WITH a factor mints unchanged (zero-tax)", %{conn: conn} do
      i = idp()
      {org, ws} = setup_conn(i.cert_pem, %{allow_idp_initiated: true})
      {:ok, _} = Tenancy.set_organization_require_mfa(org.id, true)

      {:ok, user} =
        Accounts.register_user(%{email: "armed@samlctrl.com", password: "correct-horse-battery"})

      # An existing account must already be seated in the org (or carry a
      # verified org domain) for the org's IdP to sign in as it.
      {:ok, _} = Tenancy.Auth.create_membership(ws.id, user.id, "member", "user")

      secret = NimbleTOTP.secret()

      {:ok, _user, _codes} =
        Accounts.enable_totp(user, secret, totp_code_stable!(secret))

      body =
        conn
        |> post("/v1/auth/saml/#{@slug}/acs", %{
          "SAMLResponse" => signed_response("armed@samlctrl.com", i.key, i.cert_der)
        })
        |> follow_finish()
        |> json_response(201)

      assert body["token"]
      assert Accounts.verify_user_session_token(body["token"])
    end
  end

  describe "org allowed-auth-methods at SAML finish (era-bl-allowed-auth-methods)" do
    # SAML is ENTERPRISE sso — bound to this org's own connection — so it
    # answers to the "sso" term. These tests reuse the module's real signed
    # assertion fixture, so the request genuinely reaches the mint seam and
    # the refusal is not a fixture artefact.
    test "an org whose policy OMITS sso refuses SAML finish with 403", %{conn: conn} do
      i = idp()
      {org, _ws} = setup_conn(i.cert_pem, %{allow_idp_initiated: true})
      {:ok, _} = Tenancy.set_organization_allowed_auth_methods(org.id, ["password"])

      resp =
        post(conn, "/v1/auth/saml/#{@slug}/acs", %{
          "SAMLResponse" => signed_response("ssoblocked@samlctrl.com", i.key, i.cert_der)
        })
        |> follow_finish()

      body = json_response(resp, 403)
      assert_binding_cleared(resp)
      assert body["error"]["code"] == "auth_method_not_allowed"
      assert body["error"]["message"] =~ "Single sign-on is disabled"
      refute body["token"]

      # Fail closed: JIT provisioned the account but NO session exists.
      user = Accounts.get_user_by_email("ssoblocked@samlctrl.com")
      assert user
      refute Repo.exists?(from s in Barkpark.Accounts.UserSession, where: s.user_id == ^user.id)

      assert Repo.exists?(
               from e in Barkpark.Audit.Event,
                 where: e.action == "auth_method_not_allowed" and e.subject == ^user.id
             )
    end

    test "an org whose policy INCLUDES sso mints unchanged", %{conn: conn} do
      i = idp()
      {org, _ws} = setup_conn(i.cert_pem, %{allow_idp_initiated: true})
      {:ok, _} = Tenancy.set_organization_allowed_auth_methods(org.id, ["sso"])

      body =
        conn
        |> post("/v1/auth/saml/#{@slug}/acs", %{
          "SAMLResponse" => signed_response("ssook@samlctrl.com", i.key, i.cert_der)
        })
        |> follow_finish()
        |> json_response(201)

      assert body["token"]
      assert Accounts.verify_user_session_token(body["token"])
    end

    test "an org with NO policy mints unchanged (zero tax)", %{conn: conn} do
      i = idp()
      {_org, _ws} = setup_conn(i.cert_pem, %{allow_idp_initiated: true})

      body =
        conn
        |> post("/v1/auth/saml/#{@slug}/acs", %{
          "SAMLResponse" => signed_response("nopolicy@samlctrl.com", i.key, i.cert_der)
        })
        |> follow_finish()
        |> json_response(201)

      assert body["token"]
    end
  end

  test "failed ACS callbacks land on the audit trail (era-w8)", %{conn: conn} do
    no_connection =
      post(conn, "/v1/auth/saml/no-such-org/acs", %{"SAMLResponse" => Base.encode64("<x/>")})

    i = idp()
    setup_conn(i.cert_pem, %{allow_idp_initiated: true})

    malformed =
      post(scoped_conn(), "/v1/auth/saml/#{@slug}/acs", %{"SAMLResponse" => "!!!not-base64!!!"})

    other = idp()

    rejected =
      post(scoped_conn(), "/v1/auth/saml/#{@slug}/acs", %{
        "SAMLResponse" => signed_response("victim@samlctrl.com", other.key, other.cert_der)
      })

    for {response, status} <- [{no_connection, 404}, {malformed, 400}, {rejected, 401}] do
      assert json_response(response, status)
      assert get_resp_header(response, "set-cookie") == []
    end

    failures = Repo.all(from e in Barkpark.Audit.Event, where: e.action == "sso_login_failed")
    reasons = Enum.map(failures, & &1.metadata["reason"])

    assert length(failures) == 3
    assert Enum.all?(failures, &(&1.metadata["provider"] == "saml"))
    assert "no_connection" in reasons
    assert "invalid_base64" in reasons
  end

  # task-223e04ce556b1950: a bearer assertion is single-use (SAML Profiles
  # §4.1.4.5). esaml's validate_assertion/2 checked nothing of the kind.
  describe "replay" do
    test "the SAME signed response POSTed twice logs in once", %{conn: conn} do
      i = idp()
      setup_conn(i.cert_pem, %{allow_idp_initiated: true})
      saml_response = signed_response("replay@samlctrl.com", i.key, i.cert_der)

      first = post(conn, "/v1/auth/saml/#{@slug}/acs", %{"SAMLResponse" => saml_response})
      assert follow_finish(first).status == 201

      second =
        scoped_conn() |> post("/v1/auth/saml/#{@slug}/acs", %{"SAMLResponse" => saml_response})

      assert second.status == 401
      refute json_response(second, 401)["token"]
    end

    test "re-wrapping the same signed assertion in a new envelope is still a replay",
         %{conn: conn} do
      i = idp()
      setup_conn(i.cert_pem, %{allow_idp_initiated: true})
      saml_response = signed_response("rewrap@samlctrl.com", i.key, i.cert_der)

      assert conn
             |> post("/v1/auth/saml/#{@slug}/acs", %{"SAMLResponse" => saml_response})
             |> follow_finish()
             |> Map.fetch!(:status) == 201

      # The envelope is unsigned: give it a new ID so its digest differs.
      rewrapped =
        saml_response
        |> Base.decode64!()
        |> String.replace(
          ~s(<samlp:Response xmlns:samlp="urn:oasis:names:tc:SAML:2.0:protocol">),
          ~s(<samlp:Response xmlns:samlp="urn:oasis:names:tc:SAML:2.0:protocol" ID="_wrap2">)
        )
        |> Base.encode64()

      refute rewrapped == saml_response

      again = scoped_conn() |> post("/v1/auth/saml/#{@slug}/acs", %{"SAMLResponse" => rewrapped})
      assert again.status == 401
    end

    test "CONTROL: a different assertion from the same IdP still logs in", %{conn: conn} do
      i = idp()
      setup_conn(i.cert_pem, %{allow_idp_initiated: true})

      a = signed_response("first@samlctrl.com", i.key, i.cert_der)
      b = signed_response("second@samlctrl.com", i.key, i.cert_der)

      assert conn
             |> post("/v1/auth/saml/#{@slug}/acs", %{"SAMLResponse" => a})
             |> follow_finish()
             |> Map.fetch!(:status) == 201

      assert scoped_conn()
             |> post("/v1/auth/saml/#{@slug}/acs", %{"SAMLResponse" => b})
             |> follow_finish()
             |> Map.fetch!(:status) == 201
    end
  end

  test "POST ACS with a bad base64 body is 400", %{conn: conn} do
    i = idp()
    setup_conn(i.cert_pem, %{allow_idp_initiated: true})

    assert conn
           |> post("/v1/auth/saml/#{@slug}/acs", %{"SAMLResponse" => "!!!not-base64!!!"})
           |> json_response(400)
  end

  test "start for an org without a SAML connection is 404", %{conn: conn} do
    assert conn |> get("/v1/auth/saml/no-such-org/start") |> json_response(404)
  end

  # acpc-w1-sso-list-param-guard: the :sso_browser pipeline carries NO auth
  # plug, so both of these are reachable by an unauthenticated caller who only
  # knows an org slug with a configured SamlConnection. Before the
  # `when is_binary(encoded)` head guards, a list-valued param slipped past the
  # action head and raised FunctionClauseError inside Base.decode64/2 — below
  # the action frame, so Phoenix's ActionClauseError→400 conversion never
  # applied and the caller got a 500.
  test "POST ACS with a LIST-valued SAMLResponse is 400, not a 500", %{conn: conn} do
    i = idp()
    setup_conn(i.cert_pem, %{allow_idp_initiated: true})

    assert conn
           |> post("/v1/auth/saml/#{@slug}/acs", %{"SAMLResponse" => ["abc"]})
           |> json_response(400)
  end

  # EEF-CVE-2026-28809 (esaml XXE): a DOCTYPE-bearing body used to reach
  # xmerl, whose entity refusal is an EXIT the action never caught — a 500.
  # It is now refused before the parse, as an ordinary rejected assertion.
  test "POST ACS with a DOCTYPE/XXE SAMLResponse is a 401 refusal, not a 500", %{conn: conn} do
    i = idp()
    setup_conn(i.cert_pem, %{allow_idp_initiated: true})

    xml = """
    <?xml version="1.0"?>
    <!DOCTYPE r [<!ENTITY xxe SYSTEM "file:///etc/hosts">]>
    <samlp:Response xmlns:samlp="urn:oasis:names:tc:SAML:2.0:protocol" ID="_x1" Version="2.0">&xxe;</samlp:Response>
    """

    body =
      conn
      |> post("/v1/auth/saml/#{@slug}/acs", %{"SAMLResponse" => Base.encode64(xml)})
      |> json_response(401)

    assert body["error"]["code"] == "unauthorized"
  end

  test "POST SLO with a DOCTYPE/XXE SAMLRequest is a 401 refusal, not a 500", %{conn: conn} do
    i = idp()

    setup_conn(i.cert_pem, %{
      idp_slo_url: "https://idp.example.com/slo",
      allow_idp_initiated: true
    })

    xml = """
    <?xml version="1.0"?>
    <!DOCTYPE r [<!ENTITY xxe SYSTEM "file:///etc/hosts">]>
    <samlp:LogoutRequest xmlns:samlp="urn:oasis:names:tc:SAML:2.0:protocol" ID="_l1" Version="2.0">&xxe;</samlp:LogoutRequest>
    """

    assert conn
           |> post("/v1/auth/saml/#{@slug}/slo", %{"SAMLRequest" => Base.encode64(xml)})
           |> json_response(401)
  end

  # task-f5fa1c456a7e9877: the parser refuses names outside the SAML
  # vocabulary before xmerl runs, so an unsigned body full of unknown names
  # adds no atoms and is refused.
  describe "a body with thousands of unknown XML names" do
    defp unknown_names_body(root) do
      names =
        for _ <- 1..5000 do
          tag = "e" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
          attr = "a" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
          ~s(<#{tag} #{attr}="1"/>)
        end

      ~s(<samlp:#{root} xmlns:samlp="urn:oasis:names:tc:SAML:2.0:protocol" ID="_n1" Version="2.0">) <>
        Enum.join(names) <> "</samlp:#{root}>"
    end

    defp atom_growth(fun) do
      before = :erlang.system_info(:atom_count)
      result = fun.()
      {result, :erlang.system_info(:atom_count) - before}
    end

    test "ACS refuses the SAMLResponse with no atom growth", %{conn: conn} do
      i = idp()
      setup_conn(i.cert_pem, %{allow_idp_initiated: true})
      body = Base.encode64(unknown_names_body("Response"))

      # Warm-up: the first refusal loads code, which adds atoms of its own.
      post(conn, "/v1/auth/saml/#{@slug}/acs", %{"SAMLResponse" => body})

      {resp, growth} =
        atom_growth(fn ->
          post(scoped_conn(), "/v1/auth/saml/#{@slug}/acs", %{
            "SAMLResponse" => Base.encode64(unknown_names_body("Response"))
          })
        end)

      IO.puts("ACS: 10000 unknown names, atom_count grew by #{growth}")
      assert json_response(resp, 401)["error"]["code"] == "unauthorized"
      assert growth < 20
    end

    test "SLO refuses the SAMLRequest with no atom growth", %{conn: conn} do
      i = idp()

      setup_conn(i.cert_pem, %{
        idp_slo_url: "https://idp.example.com/slo",
        allow_idp_initiated: true
      })

      post(conn, "/v1/auth/saml/#{@slug}/slo", %{
        "SAMLRequest" => Base.encode64(unknown_names_body("LogoutRequest"))
      })

      {resp, growth} =
        atom_growth(fn ->
          post(scoped_conn(), "/v1/auth/saml/#{@slug}/slo", %{
            "SAMLRequest" => Base.encode64(unknown_names_body("LogoutRequest"))
          })
        end)

      IO.puts("SLO: 10000 unknown names, atom_count grew by #{growth}")
      assert json_response(resp, 401)
      assert growth < 20
    end
  end

  test "POST SLO with a LIST-valued SAMLRequest is 400, not a 500", %{conn: conn} do
    i = idp()

    setup_conn(i.cert_pem, %{
      idp_slo_url: "https://idp.example.com/slo",
      allow_idp_initiated: true
    })

    assert conn
           |> post("/v1/auth/saml/#{@slug}/slo", %{"SAMLRequest" => ["abc"]})
           |> json_response(400)
  end

  # The missing-param fallback clauses (saml_controller.ex acs/2 and slo/2
  # second heads) are what the guarded heads fall through to — pin them so the
  # guard can never be "fixed" by deleting the fallback.
  test "POST ACS with no SAMLResponse at all is still 400", %{conn: conn} do
    i = idp()
    setup_conn(i.cert_pem, %{allow_idp_initiated: true})

    body = conn |> post("/v1/auth/saml/#{@slug}/acs", %{}) |> json_response(400)
    # §9 envelope, not the bare string this used to answer: a client branches on
    # `code`, and `request_id` is what correlates the refusal to the log line.
    assert body["error"]["code"] == "malformed"
    assert body["error"]["message"] == "SAMLResponse is required"
    assert is_binary(body["error"]["request_id"])
  end

  test "POST SLO with no SAMLRequest at all is still 400", %{conn: conn} do
    i = idp()

    setup_conn(i.cert_pem, %{
      idp_slo_url: "https://idp.example.com/slo",
      allow_idp_initiated: true
    })

    body = conn |> post("/v1/auth/saml/#{@slug}/slo", %{}) |> json_response(400)
    assert body["error"]["code"] == "malformed"
    assert body["error"]["message"] == "SAMLRequest is required"
    assert is_binary(body["error"]["request_id"])
  end

  describe "Single Logout" do
    test "IdP LogoutRequest revokes the named session, replies with a LogoutResponse form, and audits",
         %{conn: conn} do
      i = idp()

      setup_conn(i.cert_pem, %{
        idp_slo_url: "https://idp.example.com/slo",
        allow_idp_initiated: true
      })

      # SAML login carrying a SessionIndex — birth context lands on the session.
      token =
        conn
        |> post("/v1/auth/saml/#{@slug}/acs", %{
          "SAMLResponse" =>
            signed_response("slo@samlctrl.com", i.key, i.cert_der, session_index: "idx-1")
        })
        |> follow_finish()
        |> json_response(201)
        |> Map.fetch!("token")

      assert Accounts.verify_user_session_token(token)

      # The IdP front-channels its signed LogoutRequest to our SLO endpoint.
      resp =
        scoped_conn()
        |> post("/v1/auth/saml/#{@slug}/slo", %{
          "SAMLRequest" =>
            signed_logout_request("slo@samlctrl.com", i.key, i.cert_der, session_index: "idx-1")
        })

      html = response(resp, 200)
      # The auto-submit LogoutResponse form pointing back at the IdP.
      assert html =~ "SAMLResponse"
      assert html =~ "https://idp.example.com/slo"

      # CSP survival (task-0fc9d55c): the :sso_browser pipeline bypasses
      # root.html.heex, so slo/2 sets a strict script-src 'nonce-…' by hand and
      # esaml stamps the SAME nonce onto its auto-submit <script>. Prove the
      # policy is present, has no 'unsafe-inline' (a real backstop, not vacuous
      # green), the script carries the exact header nonce, and the form still
      # auto-submits — so the logout completes under the tightened policy.
      [policy] = get_resp_header(resp, "content-security-policy")
      assert [_, nonce] = Regex.run(~r/script-src 'self' 'nonce-([^']+)'/, policy)
      refute policy =~ "'unsafe-inline'"
      assert html =~ ~s|<script nonce="#{nonce}">|
      assert html =~ "saml-req-form"
      assert html =~ ".submit()"

      # Sobelow Config.Headers fix (task-f76e9b7b): the SLO auto-submit HTML form
      # rides the :sso_browser pipeline, which now sets secure browser headers.
      # Regression fence — this HTML page must never ship without them again.
      # (Phoenix 1.8's put_secure_browser_headers sets nosniff/referrer-policy/
      # permitted-cross-domain-policies; it no longer emits x-frame-options.)
      assert get_resp_header(resp, "x-content-type-options") == ["nosniff"]
      assert get_resp_header(resp, "referrer-policy") == ["strict-origin-when-cross-origin"]

      # The named session is dead; the SLO is on the audit chain.
      refute Accounts.verify_user_session_token(token)
      assert Repo.one(from e in Barkpark.Audit.Event, where: e.action == "saml_slo")
    end

    test "a LogoutRequest signed by an UNTRUSTED key revokes nothing (401)", %{conn: conn} do
      i = idp()

      setup_conn(i.cert_pem, %{
        idp_slo_url: "https://idp.example.com/slo",
        allow_idp_initiated: true
      })

      token =
        conn
        |> post("/v1/auth/saml/#{@slug}/acs", %{
          "SAMLResponse" =>
            signed_response("victim@samlctrl.com", i.key, i.cert_der, session_index: "idx-2")
        })
        |> follow_finish()
        |> json_response(201)
        |> Map.fetch!("token")

      attacker = idp()

      assert scoped_conn()
             |> post("/v1/auth/saml/#{@slug}/slo", %{
               "SAMLRequest" =>
                 signed_logout_request("victim@samlctrl.com", attacker.key, attacker.cert_der,
                   session_index: "idx-2"
                 )
             })
             |> json_response(401)

      # The session survives the forged logout.
      assert Accounts.verify_user_session_token(token)
    end

    test "logout of a SAML-born session returns the SP-initiated slo_url", %{conn: conn} do
      i = idp()

      setup_conn(i.cert_pem, %{
        idp_slo_url: "https://idp.example.com/slo",
        allow_idp_initiated: true
      })

      token =
        conn
        |> post("/v1/auth/saml/#{@slug}/acs", %{
          "SAMLResponse" =>
            signed_response("bye@samlctrl.com", i.key, i.cert_der, session_index: "idx-3")
        })
        |> follow_finish()
        |> json_response(201)
        |> Map.fetch!("token")

      body =
        scoped_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> delete("/v1/auth/logout")
        |> json_response(200)

      assert body["ok"] == true
      assert body["slo_url"] =~ "https://idp.example.com/slo?"
      assert body["slo_url"] =~ "SAMLRequest="
      refute Accounts.verify_user_session_token(token)
    end

    test "logout of a SAML session on an SLO-less connection stays local (no slo_url)", %{
      conn: conn
    } do
      i = idp()
      setup_conn(i.cert_pem, %{allow_idp_initiated: true})

      token =
        conn
        |> post("/v1/auth/saml/#{@slug}/acs", %{
          "SAMLResponse" => signed_response("local@samlctrl.com", i.key, i.cert_der)
        })
        |> follow_finish()
        |> json_response(201)
        |> Map.fetch!("token")

      body =
        scoped_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> delete("/v1/auth/logout")
        |> json_response(200)

      assert body["ok"] == true
      refute Map.has_key?(body, "slo_url")
      refute Accounts.verify_user_session_token(token)
    end
  end

  # task arpss-classa-lowsev-hygiene-rulings, site 2 (REDACT). Both arms below
  # are PRE-AUTH — an unauthenticated caller reaches them — so the esaml/xmerl
  # validation term, which names the exact check that failed, must not be
  # echoed. These fences pin BOTH halves of the ruling: the client sees only
  # the coarse class, and the raw term is still in the log for ops.
  describe "pre-auth SAML failures answer a coarse reason, not the raw term" do
    test "a forged ACS assertion answers assertion_invalid; the raw term is log-only",
         %{conn: _conn} do
      i = idp()
      setup_conn(i.cert_pem, %{allow_idp_initiated: true})
      attacker = idp()

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          body =
            scoped_conn()
            |> post("/v1/auth/saml/#{@slug}/acs", %{
              "SAMLResponse" =>
                signed_response("victim@samlctrl.com", attacker.key, attacker.cert_der)
            })
            |> json_response(401)

          send(self(), {:acs_body, body})
        end)

      assert_received {:acs_body, body}
      assert body["error"]["details"]["reason"] == "assertion_invalid"

      # Control: the raw term IS on the server log (ops keep the triage value).
      raw = raw_reason!(log, "SAML ACS rejected an assertion")
      refute raw == "assertion_invalid"
      assert String.length(raw) > 4

      # The fence: none of that raw term reaches the client.
      refute Jason.encode!(body) =~ raw
    end

    test "a forged SLO LogoutRequest answers logout_request_invalid; raw term is log-only",
         %{conn: _conn} do
      i = idp()

      setup_conn(i.cert_pem, %{
        idp_slo_url: "https://idp.example.com/slo",
        allow_idp_initiated: true
      })

      attacker = idp()

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          body =
            scoped_conn()
            |> post("/v1/auth/saml/#{@slug}/slo", %{
              "SAMLRequest" =>
                signed_logout_request("victim@samlctrl.com", attacker.key, attacker.cert_der,
                  session_index: "idx-redact"
                )
            })
            |> json_response(401)

          send(self(), {:slo_body, body})
        end)

      assert_received {:slo_body, body}
      assert body["error"]["details"]["reason"] == "logout_request_invalid"

      raw = raw_reason!(log, "SAML SLO rejected a LogoutRequest")
      refute raw == "logout_request_invalid"
      assert String.length(raw) > 4

      refute Jason.encode!(body) =~ raw
    end
  end

  # Pulls the `inspect(reason)` tail off the controller's Logger.warning line.
  defp raw_reason!(log, prefix) do
    case Regex.run(~r/#{Regex.escape(prefix)} \(org_slug=[^)]*\): (.+)/, log) do
      [_, raw] -> String.trim(raw)
      nil -> flunk("no #{inspect(prefix)} log line found in:\n#{log}")
    end
  end
end
