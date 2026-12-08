defmodule BarkparkWeb.LiveViewCookieExceptionTest do
  @moduledoc """
  The two LiveView framework cookies (`__phoenix_flash__`,
  `__phoenix_reload_status__`) are the only cookies Studio's scripts may set
  (lead ruling, Barkifact P1). The ruling's conditions that are runtime facts
  are proven here; the static ones (only those two names, host-only `path=/`
  with no Domain, nothing in api/lib reading them) are asserted by
  `scripts/cookie-scope-check.sh` rule 4.

    * The flash cookie is a SIGNED token, verified server-side: a tampered or
      foreign-signed value reads as an empty flash.
    * Neither cookie authenticates: presenting them signs nobody in.
  """
  use BarkparkWeb.ConnCase, async: true

  alias Phoenix.LiveView.Utils

  test "a flash signed by this endpoint verifies" do
    token = Utils.sign_flash(BarkparkWeb.Endpoint, %{"info" => "saved"})
    assert Utils.verify_flash(BarkparkWeb.Endpoint, token) == %{"info" => "saved"}
  end

  test "a tampered or forged flash cookie is ignored" do
    token = Utils.sign_flash(BarkparkWeb.Endpoint, %{"info" => "saved"})
    [head | rest] = String.split(token, ".")
    tampered = Enum.join([head <> "x" | rest], ".")

    assert Utils.verify_flash(BarkparkWeb.Endpoint, tampered) == %{}
    assert Utils.verify_flash(BarkparkWeb.Endpoint, "not-a-token") == %{}

    forged = Phoenix.Token.sign(String.duplicate("k", 64), "flash", %{"info" => "x"})
    assert Utils.verify_flash(BarkparkWeb.Endpoint, forged) == %{}
  end

  test "neither framework cookie signs a browser in" do
    flash = Utils.sign_flash(BarkparkWeb.Endpoint, %{"info" => "hi"})

    # On a LiveView admin route, a validly signed `__phoenix_flash__` still
    # hits `LiveAuth :admin` unauthenticated and redirects identically to a
    # cookie-less request.
    with_flash =
      scoped_conn()
      |> put_req_cookie("__phoenix_flash__", flash)
      |> get("/studio/styleguide")

    bare_live = get(scoped_conn(), "/studio/styleguide")

    assert with_flash.status == 302
    assert redirected_to(with_flash) == redirected_to(bare_live)

    # On a LiveView route, `__phoenix_reload_status__` is intercepted by
    # `Phoenix.LiveView.Static.render/3` before `on_mount`: LiveView deletes
    # the cookie and aborts with `ReloadError` (500) rather than mounting or
    # authenticating the view.
    assert {500, headers, _body} =
             assert_error_sent(500, fn ->
               scoped_conn()
               |> put_req_cookie("__phoenix_reload_status__", "1")
               |> get("/studio/styleguide")
             end)

    assert Enum.any?(headers, fn {k, v} ->
             String.downcase(k) == "set-cookie" and
               String.starts_with?(v, "__phoenix_reload_status__=;")
           end)

    # On a non-LiveView session-gated route (where Static.render/3 does not
    # run), presenting both cookies together still runs unauthenticated.
    with_both =
      scoped_conn()
      |> put_req_header("accept", "application/json")
      |> put_req_cookie("__phoenix_flash__", flash)
      |> put_req_cookie("__phoenix_reload_status__", "1")
      |> get("/v1/auth/me")

    bare_session =
      scoped_conn()
      |> put_req_header("accept", "application/json")
      |> get("/v1/auth/me")

    assert with_both.status == 401
    assert with_both.status == bare_session.status
  end
end
