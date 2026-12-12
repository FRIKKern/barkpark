defmodule Barkpark.CoreBoundary do
  @moduledoc """
  Who owns a file, a module, a route or a socket: core or a plugin. Shared by
  the two checks decision 0020 asks for (the core-boundary decision of the
  core-and-add-ons plan; docs/contracts/product-era.md, plugin tests 3 and 4):

    * `test/barkpark/core_boundary_test.exs`, test 3: core never names a
      plugin. A ratchet over `mix xref graph`, the router and the endpoint.
    * `test/barkpark/plugin_removal_boot_test.exs`, test 4: core boots with
      each plugin removed in turn, and nothing of that plugin is left.

  ## The rule for "plugin code"

  Paths are relative to `api/`.

    * `lib/barkpark/plugins/<name>.ex` is a plugin's entry file when it says
      `use Barkpark.Plugin`. Its tree is that file plus `lib/barkpark/plugins/<name>/`.
    * Every other directory under `lib/barkpark/plugins/` is a plugin tree too,
      named after the directory (Indx has a tree but no entry module yet), except
      the plugin system's own directories in `@plugin_system_dirs`.
    * `priv/plugins/<name>/lib/` is a bundled plugin's tree.

  Everything else under `lib/` is core. Plugin code that still lives in core
  (a socket in `lib/barkpark_web/channels/`, say) counts as core here: its
  reach into its plugin's tree is an edge, and the route and socket rows catch
  what the router and endpoint mount by hand.
  """

  alias BarkparkWeb.Plugs.PluginRouteGuard

  # The plugin system itself: registry, settings and the core `bp` verbs.
  @plugin_system_dirs ~w(capabilities registry settings)

  @baseline_path "test/support/core_boundary_baseline.tsv"

  def baseline_path, do: @baseline_path

  # ── Ownership ─────────────────────────────────────────────────────────

  @doc "The plugin that owns `path` (relative to api/), or nil for core."
  def file_owner(path, reader \\ &File.read/1) do
    cond do
      m = Regex.run(~r{^lib/barkpark/plugins/([a-z_]+)/}, path) ->
        name = Enum.at(m, 1)
        if name in @plugin_system_dirs, do: nil, else: name

      m = Regex.run(~r{^lib/barkpark/plugins/([a-z_]+)\.ex$}, path) ->
        if entry_file?(path, reader), do: Enum.at(m, 1)

      m = Regex.run(~r{^priv/plugins/([a-z_]+)/lib/}, path) ->
        Enum.at(m, 1)

      true ->
        nil
    end
  end

  defp entry_file?(path, reader) do
    case reader.(path) do
      {:ok, src} -> Regex.match?(~r/^\s*use Barkpark\.Plugin\b/m, src)
      _ -> false
    end
  end

  @doc "The api/-relative source file of a compiled module, or nil."
  def module_file(mod) do
    with true <- Code.ensure_loaded?(mod),
         src when is_list(src) <- mod.module_info(:compile)[:source] do
      Path.relative_to(List.to_string(src), File.cwd!())
    else
      _ -> nil
    end
  end

  def module_owner(mod) when is_atom(mod) do
    case module_file(mod) do
      nil -> nil
      file -> file_owner(file)
    end
  end

  def module_owner(_), do: nil

  @doc """
  Registered plugins, read from `priv/plugins/*/plugin.json`: a list of
  `%{name: "quiz", module: Barkpark.Plugins.Quiz}`.
  """
  def plugins do
    "priv/plugins/*/plugin.json"
    |> Path.wildcard()
    |> Enum.map(fn path ->
      json = path |> File.read!() |> Jason.decode!()
      name = json["plugin_name"] || json["name"] || path |> Path.dirname() |> Path.basename()
      %{name: name, module: Module.concat([json["module"]])}
    end)
    |> Enum.sort_by(& &1.name)
  end

  @doc "Every module a plugin's own `register_routes/1` names, mapped to the plugin."
  def route_spec_owners do
    for %{name: name, module: mod} <- plugins(),
        Code.ensure_loaded?(mod) and function_exported?(mod, :register_routes, 1),
        scope <- PluginRouteGuard.scopes(),
        spec <- safe_routes(mod, scope),
        into: %{} do
      {elem(spec, 2), name}
    end
  end

  defp safe_routes(mod, scope) do
    case mod.register_routes(%{scope: scope, phase: :compile}) do
      list when is_list(list) -> Enum.filter(list, &(is_tuple(&1) and tuple_size(&1) >= 4))
      _ -> []
    end
  rescue
    _ -> []
  end

  def plugins_path_owner(path, names) do
    owner = path_owner(path, names)
    if owner && String.contains?(path, "/plugins/#{owner}"), do: owner
  end

  @doc "A URL path that names a plugin: `/<name>/…` or `…/plugins/<name>/…`."
  def path_owner(path, names) do
    segs = String.split(path, "/", trim: true)

    by_plugins =
      segs |> Enum.chunk_every(2, 1, :discard) |> Enum.find(&match?(["plugins", _], &1))

    cond do
      by_plugins && Enum.at(by_plugins, 1) in names -> Enum.at(by_plugins, 1)
      segs != [] and hd(segs) in names -> hd(segs)
      true -> nil
    end
  end

  # ── Test 3: the edges core has into plugins ───────────────────────────

  @doc """
  Parses `mix xref graph --format dot` into `[{source, sink, label}]`.
  Raises on a graph with no edges: a check with nothing to check fails.
  """
  def parse_dot(dot) do
    edges =
      for line <- String.split(dot, "\n"),
          [_, a, b | rest] <- [
            Regex.run(~r/^\s*"([^"]+)" -> "([^"]+)"(?:\s*\[label="\(([a-z]+)\)"\])?/, line)
          ] do
        {a, b, List.first(rest) || "runtime"}
      end

    if edges == [], do: raise(ArgumentError, "the xref graph has no edges: nothing was checked")
    edges
  end

  @doc """
  The core → plugin rows in an xref edge list: `%{{"xref", plugin, core_file} => [edge]}`.

  `explained` is a set of sink files whose module a plugin's own route specs
  name. The router reaches those through the `plugin_routes/1` macro, which is
  the contract, so `lib/barkpark_web/router.ex` edges to them are not rows.
  The route rows below check the router route by route instead.
  """
  def xref_rows(edges, owner \\ &file_owner/1, explained \\ MapSet.new()) do
    owners =
      edges
      |> Enum.flat_map(fn {a, b, _} -> [a, b] end)
      |> Enum.uniq()
      |> Map.new(&{&1, owner.(&1)})

    if Enum.all?(owners, fn {_f, o} -> is_nil(o) end),
      do:
        raise(ArgumentError, "no file in the xref graph belongs to a plugin: nothing was checked")

    edges
    |> Enum.filter(fn {a, b, _} ->
      String.starts_with?(a, "lib/") and is_nil(owners[a]) and not is_nil(owners[b]) and
        not (a == "lib/barkpark_web/router.ex" and MapSet.member?(explained, b))
    end)
    |> Enum.group_by(fn {a, b, _} -> {"xref", owners[b], a} end, &edge_text/1)
  end

  @doc """
  The compile-time `private` map of one route, which carries the kill-switch
  stamp. `__routes__/0` drops it, so the route is matched once with its
  parameters filled in, and only a match on the same pattern counts.
  """
  def route_private(router, %{verb: verb, path: path}) do
    method = if verb == :*, do: "GET", else: verb |> to_string() |> String.upcase()

    Enum.find_value(["zz-core-boundary-probe", "zz-core-boundary-probe-2"], fn filler ->
      segs =
        for s <- String.split(path, "/", trim: true),
            do: if(String.starts_with?(s, [":", "*"]), do: filler, else: s)

      case router.__match_route__(method, segs, "localhost") do
        {%{route: ^path}, {private, _assigns}, _pipes, _dispatch} when is_map(private) -> private
        _ -> nil
      end
    end) || raise ArgumentError, "could not match route #{method} #{path} to read its stamp"
  end

  @doc """
  Router routes that reach a plugin's module without the kill-switch stamp the
  `plugin_routes/1` macro puts on every route it emits: routes wired by hand.
  """
  def route_rows(
        routes,
        spec_owners,
        names,
        mod_owner \\ &module_owner/1,
        private_of \\ & &1.private
      ) do
    # Only `…/plugins/<name>/…` attributes a route by its path: core owns
    # top-level paths such as `/media`, which share a word with a plugin.
    key = PluginRouteGuard.private_key()

    for route <- routes,
        target = route_target(route),
        owner =
          spec_owners[target] || mod_owner.(target) || plugins_path_owner(route.path, names),
        not Map.has_key?(private_of.(route), key),
        into: %{} do
      verb = route.verb |> to_string() |> String.upcase()
      {{"route", owner, "#{verb} #{route.path}"}, [inspect(target)]}
    end
  end

  defp route_target(%{metadata: %{phoenix_live_view: {mod, _, _, _}}}), do: mod
  defp route_target(%{plug: plug}), do: plug

  @socket_fix "plugin sockets are declared by the plugin; remove the hand-written line"

  @doc """
  Hand-written endpoint sockets (the endpoint's `__core_sockets__/0`) whose
  module or path belongs to a plugin. A module belongs to a plugin when a
  plugin's `sockets/0` declares it (`declared`, `%{module => plugin}`), when
  it lives in a plugin's tree, or when its path names the plugin.

  A declared socket gets no pass: written into the endpoint as well, the
  hand-written line wins and the declared copy is skipped, so the socket
  stays mounted with its plugin off.
  """
  def socket_rows(sockets, names, mod_owner \\ &module_owner/1, declared \\ %{}) do
    for {path, mod, _opts} <- sockets,
        owner = declared[mod] || mod_owner.(mod) || path_owner(path, names),
        into: %{} do
      {{"socket", owner, path}, ["#{inspect(mod)}: #{@socket_fix}"]}
    end
  end

  @doc "The socket rows of `endpoint`'s hand-written `socket/3` lines."
  def endpoint_socket_rows(endpoint \\ BarkparkWeb.Endpoint) do
    socket_rows(
      endpoint.__core_sockets__(),
      Enum.map(plugins(), & &1.name),
      &module_owner/1,
      declared_sockets()
    )
  end

  @doc "Runs the live checks over the compiled tree. Returns `%{row => detail}`."
  def measure(dot) do
    names = Enum.map(plugins(), & &1.name)
    spec_owners = route_spec_owners()

    explained =
      spec_owners
      |> Map.keys()
      |> Enum.map(&module_file/1)
      |> Enum.reject(&is_nil/1)
      |> MapSet.new()

    xref =
      dot
      |> parse_dot()
      |> xref_rows(&file_owner/1, explained)

    private_of = &route_private(BarkparkWeb.Router, &1)

    xref
    |> Map.merge(
      route_rows(BarkparkWeb.Router.__routes__(), spec_owners, names, &module_owner/1, private_of)
    )
    |> Map.merge(endpoint_socket_rows())
  end

  @doc """
  Every socket module a registered plugin's own `sockets/0` declares, mapped
  to that plugin: `%{BarkparkWeb.QuizSocket => "quiz"}`.
  """
  def declared_sockets do
    for %{name: name, module: mod} <- plugins(),
        Code.ensure_loaded?(mod) and function_exported?(mod, :sockets, 0),
        {_path, socket, _opts} <- safe_sockets(mod),
        into: %{},
        do: {socket, name}
  end

  defp safe_sockets(mod) do
    case mod.sockets() do
      list when is_list(list) -> Enum.filter(list, &match?({_, _, _}, &1))
      _ -> []
    end
  rescue
    _ -> []
  end

  defp edge_text({a, b, label}), do: "#{a} -> #{b} (#{label})"

  # ── The baseline ──────────────────────────────────────────────────────

  @doc "Reads baseline rows (`kind<TAB>plugin<TAB>where`), skipping `#` lines."
  def parse_baseline(text) do
    for line <- String.split(text, "\n"),
        line = String.trim_trailing(line),
        line != "" and not String.starts_with?(line, "#"),
        into: MapSet.new() do
      case String.split(line, "\t") do
        [kind, plugin, where] -> {kind, plugin, where}
        _ -> raise ArgumentError, "bad baseline row: #{inspect(line)}"
      end
    end
  end

  def format_baseline(rows) do
    rows
    |> Enum.sort_by(fn {k, p, w} -> {p, k, w} end)
    |> Enum.map_join("", fn {k, p, w} -> "#{k}\t#{p}\t#{w}\n" end)
  end

  @doc """
  Compares measured rows with the baseline. `{:ok, counts}` when they are
  equal; otherwise `{:error, new, stale}`. New rows fail: core named a plugin
  where it did not before. Stale rows fail too, so the list only shrinks and
  stays a true map.
  """
  def compare(measured, baseline) when is_map(measured) do
    found = measured |> Map.keys() |> MapSet.new()
    new = found |> MapSet.difference(baseline) |> Enum.sort()
    stale = baseline |> MapSet.difference(found) |> Enum.sort()

    if new == [] and stale == [],
      do: {:ok, found |> Enum.frequencies_by(fn {_k, p, _w} -> p end)},
      else: {:error, new, stale}
  end

  @doc "Rows the baseline gained since `base_text`. The list may only shrink."
  def growth(base_text, head_text) do
    head_text |> parse_baseline() |> MapSet.difference(parse_baseline(base_text)) |> Enum.sort()
  end
end
