defmodule BarkparkWeb.Plugs.SandboxHostTest do
  @moduledoc """
  A request for the sandbox host family never reaches Studio, the API, the
  static files or the session, and never gets a cookie.
  """
  use BarkparkWeb.ConnCase, async: true

  alias BarkparkWeb.Plugs.SandboxHost

  defmodule CookieHandler do
    @moduledoc false
    import Plug.Conn

    def serve(conn, label) do
      conn
      |> put_resp_cookie("leak", "x", domain: ".localhost")
      |> put_resp_header("set-cookie", "raw=1; Domain=.localhost")
      |> Map.update!(:resp_headers, &[{"Set-Cookie", "mixed=2; Domain=.localhost"} | &1])
      |> put_resp_header("content-security-policy", "sandbox allow-scripts; default-src 'none'")
      |> send_resp(200, "page " <> label)
    end
  end

  defmodule SilentHandler do
    @moduledoc false
    def serve(conn, _label), do: conn
  end

  defmodule UnsandboxedHandler do
    @moduledoc false
    import Plug.Conn

    def serve(conn, _label) do
      conn
      |> put_resp_header("content-security-policy", "default-src 'self';")
      |> send_resp(200, "<svg/>")
    end
  end

  defmodule RaisingHandler do
    @moduledoc false
    def serve(_conn, _label), do: raise("boom")
  end

  defmodule CspHandler do
    @moduledoc false
    import Plug.Conn

    def serve(conn, _label) do
      csp = Process.get(:test_csp)
      conn |> put_resp_header("content-security-policy", csp) |> send_resp(200, "page")
    end
  end

  defmodule ExitHandler do
    @moduledoc false
    def serve(_conn, _label), do: exit(:timeout)
  end

  defmodule NonConnHandler do
    @moduledoc false
    def serve(_conn, _label), do: :oops
  end

  defmodule SentThenRaiseHandler do
    @moduledoc false
    import Plug.Conn

    def serve(conn, _label) do
      _sent = send_resp(conn, 200, "already sent")
      raise "after send"
    end
  end

  defmodule ThrowingHandler do
    @moduledoc false
    def serve(_conn, _label), do: throw(:nope)
  end

  defmodule SameOriginHandler do
    @moduledoc false
    import Plug.Conn

    def serve(conn, _label) do
      conn
      |> put_resp_header(
        "content-security-policy",
        "sandbox allow-scripts allow-same-origin allow-popups; default-src 'none'"
      )
      |> delete_resp_header("x-content-type-options")
      |> put_resp_header("referrer-policy", "unsafe-url")
      |> send_resp(200, "page")
    end
  end

  defp frame(path, host \\ "abc.media.localhost") do
    %{scoped_conn() | host: host} |> get(path)
  end

  test "Studio, login, the API, static assets and the root all 404 on a page host" do
    for path <- ["/", "/studio", "/login", "/v1/capabilities", "/assets/app.js", "/favicon.ico"] do
      conn = frame(path)
      assert conn.status == 404, "#{path} answered #{conn.status} on the sandbox host"
      assert conn.resp_body == "Not found."
      assert get_resp_header(conn, "set-cookie") == [], "#{path} set a cookie"
      assert get_resp_header(conn, "content-security-policy") == [SandboxHost.floor_csp()]
      assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
    end
  end

  test "the parent media host and deeper names 404 too" do
    for host <- ["media.localhost", "a.b.media.localhost", "a_b.media.localhost"] do
      conn = frame("/studio", host)
      assert conn.status == 404, "#{host} answered #{conn.status}"
      assert get_resp_header(conn, "set-cookie") == []
    end
  end

  test "Studio on its own host is untouched" do
    conn = %{scoped_conn() | host: "localhost"} |> get("/login")
    assert conn.status == 200
    assert conn.resp_body =~ "<form"
  end

  test "a handler's cookies are stripped and its own CSP is kept" do
    conn =
      Phoenix.ConnTest.build_conn(:get, "/t/x/v/1/index.html")
      |> Map.put(:host, "abc.media.localhost")
      |> SandboxHost.call(handler: CookieHandler)

    assert conn.halted
    assert conn.status == 200
    assert conn.resp_body == "page abc"
    assert get_resp_header(conn, "set-cookie") == []
    refute Enum.any?(conn.resp_headers, fn {k, _} -> String.downcase(k) == "set-cookie" end)

    assert get_resp_header(conn, "content-security-policy") == [
             "sandbox allow-scripts; default-src 'none'"
           ]
  end

  test "a handler CSP without a sandbox directive gets one appended" do
    conn =
      Phoenix.ConnTest.build_conn(:get, "/x.svg")
      |> Map.put(:host, "abc.media.localhost")
      |> SandboxHost.call(handler: UnsandboxedHandler)

    assert get_resp_header(conn, "content-security-policy") == ["sandbox; default-src 'self'"]
  end

  test "a raising handler gets a guarded plain 500 with no cookie" do
    conn =
      Phoenix.ConnTest.build_conn(:get, "/x")
      |> Map.put(:host, "abc.media.localhost")
      |> SandboxHost.call(handler: RaisingHandler)

    assert conn.halted
    assert conn.status == 500
    assert conn.resp_body == "Something went wrong."
    assert get_resp_header(conn, "set-cookie") == []
    assert get_resp_header(conn, "content-security-policy") == [SandboxHost.floor_csp()]
  end

  test "allow-same-origin is stripped, and nosniff/no-referrer can't be undone by a handler" do
    conn =
      Phoenix.ConnTest.build_conn(:get, "/x")
      |> Map.put(:host, "abc.media.localhost")
      |> SandboxHost.call(handler: SameOriginHandler)

    assert get_resp_header(conn, "content-security-policy") == [
             "sandbox allow-scripts allow-popups; default-src 'none'"
           ]

    assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
    assert get_resp_header(conn, "referrer-policy") == ["no-referrer"]
  end

  test "a comma in the handler CSP (several policies) falls back to the floor" do
    for csp <- [
          "sandbox allow-scripts allow-same-origin,",
          "img-src *, sandbox allow-scripts allow-same-origin"
        ] do
      Process.put(:test_csp, csp)

      conn =
        Phoenix.ConnTest.build_conn(:get, "/x")
        |> Map.put(:host, "abc.media.localhost")
        |> SandboxHost.call(handler: CspHandler)

      assert get_resp_header(conn, "content-security-policy") == [SandboxHost.floor_csp()],
             "#{inspect(csp)} was not replaced by the floor"
    end
  end

  test "only the first sandbox directive's tokens are kept" do
    Process.put(:test_csp, "sandbox allow-scripts; sandbox allow-top-navigation; img-src 'self'")

    conn =
      Phoenix.ConnTest.build_conn(:get, "/x")
      |> Map.put(:host, "abc.media.localhost")
      |> SandboxHost.call(handler: CspHandler)

    assert get_resp_header(conn, "content-security-policy") == [
             "sandbox allow-scripts; img-src 'self'"
           ]
  end

  test "an exit or a non-conn return gets the guarded 500" do
    for handler <- [ExitHandler, NonConnHandler] do
      conn =
        Phoenix.ConnTest.build_conn(:get, "/x")
        |> Map.put(:host, "abc.media.localhost")
        |> SandboxHost.call(handler: handler)

      assert conn.status == 500, "#{inspect(handler)} answered #{inspect(conn.status)}"
      assert conn.resp_body == "Something went wrong."
    end
  end

  test "a handler that sends and then raises sends one response, its own" do
    conn =
      Phoenix.ConnTest.build_conn(:get, "/x")
      |> Map.put(:host, "abc.media.localhost")
      |> SandboxHost.call(handler: SentThenRaiseHandler)

    assert conn.halted
    assert {200, _headers, "already sent"} = Plug.Test.sent_resp(conn)
  end

  test "a throwing handler gets the guarded 500 too" do
    conn =
      Phoenix.ConnTest.build_conn(:get, "/x")
      |> Map.put(:host, "abc.media.localhost")
      |> SandboxHost.call(handler: ThrowingHandler)

    assert conn.status == 500
    assert conn.resp_body == "Something went wrong."
  end

  test "a handler that sends nothing still 404s and halts" do
    conn =
      Phoenix.ConnTest.build_conn(:get, "/x")
      |> Map.put(:host, "abc.media.localhost")
      |> SandboxHost.call(handler: SilentHandler)

    assert conn.halted
    assert conn.status == 404
  end

  test "a non-sandbox host passes through without a halt" do
    conn =
      Phoenix.ConnTest.build_conn(:get, "/studio")
      |> Map.put(:host, "localhost")
      |> SandboxHost.call(handler: CookieHandler)

    refute conn.halted
    assert conn.state == :unset
  end
end
