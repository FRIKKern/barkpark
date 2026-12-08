defmodule BarkparkWeb.EndpointTest do
  @moduledoc "LOW-15 — the session cookie is Secure only when served over HTTPS."
  use ExUnit.Case, async: false

  alias BarkparkWeb.Endpoint

  setup do
    prior = Application.get_env(:barkpark, :session_secure)
    on_exit(fn -> Application.put_env(:barkpark, :session_secure, prior) end)
    :ok
  end

  test "session cookie is not Secure on plain HTTP (default / prod-HTTP caveat)" do
    Application.put_env(:barkpark, :session_secure, false)
    refute Keyword.get(Endpoint.session_options(), :secure, false)
    # A browser drops a `__Host-` cookie that is not Secure, so plain HTTP
    # keeps the unprefixed name. It is still SameSite=Strict and host-only.
    assert Keyword.get(Endpoint.session_options(), :key) == "bp_session"
    assert Endpoint.session_key() == "bp_session"
    assert Keyword.get(Endpoint.session_options(), :same_site) == "Strict"
    refute Keyword.has_key?(Endpoint.session_options(), :domain)
  end

  test "session cookie IS Secure when PHX_SCHEME=https drives :session_secure" do
    Application.put_env(:barkpark, :session_secure, true)
    assert Keyword.get(Endpoint.session_options(), :secure) == true
    # Over HTTPS the cookie is host-only `__Host-`, Path=/, SameSite=Strict.
    assert Keyword.get(Endpoint.session_options(), :key) == "__Host-bp_session"
    assert Endpoint.session_key() == "__Host-bp_session"
    assert Keyword.get(Endpoint.session_options(), :path) == "/"
    assert Keyword.get(Endpoint.session_options(), :same_site) == "Strict"
    refute Keyword.has_key?(Endpoint.session_options(), :domain)
  end
end
