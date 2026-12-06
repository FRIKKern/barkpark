defmodule BarkparkWeb.BrowserRootBucketTest do
  @moduledoc """
  `:browser_root` is an accepted plugin route bucket, in lockstep between the
  router macro and `PluginRouteGuard`.
  """
  use ExUnit.Case, async: true

  require BarkparkWeb.Router.Plugins

  test "plugin_routes(scope: :browser_root) expands without raising" do
    ast = quote do: BarkparkWeb.Router.Plugins.plugin_routes(scope: :browser_root)
    expanded = Macro.expand(ast, __ENV__)
    assert is_list(expanded) or is_tuple(expanded)
  end

  test "an unknown scope still raises and names :browser_root among the accepted ones" do
    ast = quote do: BarkparkWeb.Router.Plugins.plugin_routes(scope: :no_such_bucket)

    error = assert_raise ArgumentError, fn -> Macro.expand(ast, __ENV__) end
    assert error.message =~ ":browser_root"
  end
end
