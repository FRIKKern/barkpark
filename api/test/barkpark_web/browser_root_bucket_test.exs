defmodule BarkparkWeb.BrowserRootBucketTest do
  @moduledoc """
  `:browser_root` is an accepted plugin route bucket, in lockstep between the
  router macro and `PluginRouteGuard`.
  """
  use ExUnit.Case, async: true

  require BarkparkWeb.Router.Plugins

  test "plugin_routes(scope: :browser_root) expands into guarded routes under /a/ only" do
    ast = quote do: BarkparkWeb.Router.Plugins.plugin_routes(scope: :browser_root)

    # Barkifact's shell declares the first ones. Whatever is declared, every
    # route sits behind PluginRouteGuard and under a reserved prefix.
    {_, paths} =
      ast
      |> Macro.expand(__ENV__)
      |> Macro.prewalk([], fn
        {verb, _, [path | _]} = node, acc when verb in [:get, :post, :put, :patch, :delete] ->
          {node, [path | acc]}

        node, acc ->
          {node, acc}
      end)

    assert Macro.to_string(Macro.expand(ast, __ENV__)) =~ "PluginRouteGuard"
    assert paths != []

    for path <- paths do
      assert Enum.any?(
               BarkparkWeb.Router.Plugins.browser_root_prefixes(),
               &String.starts_with?(path, &1)
             ),
             path
    end
  end

  test "the guard and the macro accept the same buckets (lockstep)" do
    accepted =
      try do
        Macro.expand(quote(do: BarkparkWeb.Router.Plugins.plugin_routes(scope: :nope)), __ENV__)
      rescue
        e in ArgumentError -> e.message
      end

    for scope <- BarkparkWeb.Plugs.PluginRouteGuard.scopes() do
      assert accepted =~ inspect(scope), "the macro does not accept the guard's #{inspect(scope)}"
    end

    assert :browser_root in BarkparkWeb.Plugs.PluginRouteGuard.scopes()
  end

  test "several buckets can share one callsite (the router may not grow)" do
    ast = quote do: BarkparkWeb.Router.Plugins.plugin_routes(scope: [:public_root, :browser_root])
    assert {:__block__, [], [_, _]} = Macro.expand(ast, __ENV__)
  end

  test "a :browser_root route must be a controller route under a reserved prefix" do
    ok = {:get, "/a/:page", SomeController, :show, auth: :browser_root}
    assert BarkparkWeb.Router.Plugins.check_browser_root!(ok) == :ok

    for bad <- [
          {:get, "/finder", SomeController, :show, auth: :browser_root},
          {:get, "/:x", SomeController, :show, auth: :browser_root},
          {:get, "/v1/a/x", SomeController, :show, auth: :browser_root},
          {:live, "/a/:page", SomeLive, :index, auth: :browser_root}
        ] do
      assert_raise ArgumentError, fn -> BarkparkWeb.Router.Plugins.check_browser_root!(bad) end
    end
  end

  test "an unknown scope still raises and names :browser_root among the accepted ones" do
    ast = quote do: BarkparkWeb.Router.Plugins.plugin_routes(scope: :no_such_bucket)

    error = assert_raise ArgumentError, fn -> Macro.expand(ast, __ENV__) end
    assert error.message =~ ":browser_root"
  end
end
