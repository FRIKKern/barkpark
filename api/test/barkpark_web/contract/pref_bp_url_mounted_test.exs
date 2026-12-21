defmodule BarkparkWeb.Contract.PrefBpUrlMountedTest do
  @moduledoc """
  #24760: `bp pref get/set/patch/rm` 404'd on the default workspace. bp sent
  the flat `/v1/prefs/:dataset/:key`, but the router mounts prefs only under
  `/w/:workspace_slug/p/:project_slug`.

  This test takes the LIVE `pref.*` manifest entries, builds the URL the way
  bp's `BuildURL` does on default/default (`internal/manifest/url.go`: a
  `scoped_*` tier composes `scoped_prefix`, any other tier stays flat), and asserts
  the router serves it with `UserPrefController`. The literal path is pinned on
  the Go side too (`internal/manifest/url_pref_default_scope_test.go`).
  """

  use ExUnit.Case, async: true

  alias Barkpark.Plugins.Capabilities

  @bp_path "/w/default/p/default/v1/prefs/production/recent_searches"

  @verbs [
    {"pref.get", "GET", :show},
    {"pref.set", "PUT", :update},
    {"pref.patch", "PATCH", :patch},
    {"pref.rm", "DELETE", :delete}
  ]

  # Mirrors manifest.BuildURL with ScopedMirror false and no -w/-p stated.
  defp bp_path(cmd) do
    prefix = cmd["scoped_prefix"]
    template = cmd["http"]["path_template"]

    path =
      if is_binary(prefix) and prefix != "" and String.starts_with?(cmd["auth_tier"], "scoped_"),
        do: prefix <> template,
        else: template

    path
    |> String.replace(":workspace_slug", "default")
    |> String.replace(":project_slug", "default")
    |> String.replace(":dataset", "production")
    |> String.replace(":key", "recent_searches")
  end

  defp route(method, path),
    do: Phoenix.Router.route_info(BarkparkWeb.Router, method, path, "localhost")

  test "bp pref verbs on default/default build a path the router mounts" do
    by_id = Map.new(Capabilities.manifest("admin", project: false)["commands"], &{&1["id"], &1})

    for {id, method, action} <- @verbs do
      cmd = Map.fetch!(by_id, id)
      assert cmd["http"]["method"] == method, "#{id} changed method"

      path = bp_path(cmd)
      assert path == @bp_path, "#{id}: bp would send #{path}, not the mounted #{@bp_path}"

      info = route(method, path)

      assert match?(%{plug: BarkparkWeb.UserPrefController, plug_opts: ^action}, info),
             "#{id}: #{method} #{path} is not mounted (got #{inspect(info)})"
    end
  end

  test "CONTROL: the flat /v1/prefs path is not mounted, so composing the prefix is load-bearing" do
    for {_id, method, _action} <- @verbs do
      assert route(method, "/v1/prefs/production/recent_searches") == :error
    end
  end
end
