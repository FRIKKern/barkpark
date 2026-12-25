defmodule BarkparkWeb.LoggedParamsTest do
  @moduledoc """
  Which params a log line shows as `[FILTERED]`: the `:filter_parameters` list
  in `config/config.exs`, which replaces Phoenix's own default.

  `async: false`: the Logger level and the rate limits are global.
  """
  use Barkpark.DataCase, async: false

  import Barkpark.RateLimiterSandbox
  import Barkpark.TenancyFixtures
  import ExUnit.CaptureLog
  import Phoenix.ChannelTest

  alias Barkpark.Auth
  alias BarkparkWeb.UserSocket

  @endpoint BarkparkWeb.Endpoint

  setup :reset_rate_limiter!

  setup do
    previous = Logger.level()
    Logger.configure(level: :info)
    on_exit(fn -> Logger.configure(level: previous) end)
  end

  test "a /socket connect line shows the token as [FILTERED], accepted or refused" do
    ws = create_workspace!("logged-params")
    accepted = "logged-params-accepted-#{System.unique_integer([:positive])}"
    refused = "logged-params-refused-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(accepted, "logged-params", "test", ["read"], ws.id)

    log =
      capture_log(fn ->
        assert {:ok, _} = connect(UserSocket, %{"token" => accepted, "client" => "site"})
        assert :error = connect(UserSocket, %{"token" => refused, "client" => "site"})
      end)

    # Both lines are there with their other params, so an empty log cannot pass.
    # "REFUSED CONNECTION TO" does not contain "CONNECTED TO".
    assert log =~ "CONNECTED TO BarkparkWeb.UserSocket"
    assert log =~ "REFUSED CONNECTION TO BarkparkWeb.UserSocket"
    assert length(String.split(log, ~s("client" => "site"))) == 3

    assert length(String.split(log, ~s("token" => "[FILTERED]"))) == 3
    refute log =~ accepted
    refute log =~ refused
  end

  test "the listed names are filtered at any depth, and other params stay readable" do
    hidden = ~w(password secret code html token private_key credential settings_json)

    for name <- hidden do
      assert {name, Phoenix.Logger.filter_values(%{"form" => %{name => "typed"}})} ==
               {name, %{"form" => %{name => "[FILTERED]"}}}
    end

    # Plugin settings are posted as `settings[<plugin>.<field>]`.
    assert Phoenix.Logger.filter_values(%{"settings" => %{"github.private_key" => "typed"}}) ==
             %{"settings" => %{"github.private_key" => "[FILTERED]"}}

    readable = %{"q" => "typed", "dataset" => "production", "plugin_name" => "github"}
    assert Phoenix.Logger.filter_values(readable) == readable
  end
end
