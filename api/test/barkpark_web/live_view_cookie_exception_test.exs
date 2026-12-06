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

    with_cookies =
      scoped_conn()
      |> put_req_cookie("__phoenix_flash__", flash)
      |> put_req_cookie("__phoenix_reload_status__", "1")
      |> get("/studio/styleguide")

    bare = get(scoped_conn(), "/studio/styleguide")

    assert with_cookies.status == 302
    assert redirected_to(with_cookies) == redirected_to(bare)
  end
end
