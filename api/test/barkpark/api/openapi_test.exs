defmodule Barkpark.Api.OpenApiTest do
  use ExUnit.Case, async: true

  alias Barkpark.Api.OpenApi
  alias Barkpark.Content.Errors
  alias Barkpark.Plugins.Capabilities

  # The generator is pure given a manifest; build the un-projected admin
  # superset once. (The registry may be cold in a unit run — `safe_registry`
  # in Capabilities degrades to core nouns, which is fine for these shape
  # assertions.)
  setup_all do
    manifest = Capabilities.manifest("admin", project: false)
    %{spec: OpenApi.spec(manifest), manifest: manifest}
  end

  test "top-level OpenAPI 3.1 shape", %{spec: spec} do
    assert spec["openapi"] == "3.1.0"
    assert is_map(spec["info"])
    assert is_binary(spec["info"]["title"])
    assert is_list(spec["servers"]) and spec["servers"] != []
    assert is_map(spec["paths"]) and map_size(spec["paths"]) > 0
    assert spec["components"]["securitySchemes"]["bearerAuth"]["type"] == "http"
  end

  # ── OpenAPI 3.1 structural / meta validation ────────────────────────────────
  #
  # Not a byte diff: assert the emitted document is well-formed OpenAPI 3.1 —
  # re-serializable JSON, a 3.1.x version string, and every operation carries
  # the three fields a spec consumer (an SDK generator) MUST have.

  test "emitted spec round-trips through JSON encode/decode", %{spec: spec} do
    encoded = Jason.encode!(spec)
    assert {:ok, decoded} = Jason.decode(encoded)
    assert decoded["openapi"] == "3.1.0"
    assert map_size(decoded["paths"]) == map_size(spec["paths"])
  end

  test "personal access token mint documents the request fields and returns 201", %{spec: spec} do
    post = get_in(spec, ["paths", "/v1/auth/tokens", "post"])
    props = get_in(post, ["requestBody", "content", "application/json", "schema", "properties"])

    assert Map.keys(props) |> Enum.sort() ==
             ~w(current_password expires_at name seat ttl_seconds workspace)

    assert props["ttl_seconds"]["type"] == "integer"
    assert props["current_password"]["writeOnly"]
    assert props["seat"]["enum"] == ["admin"]
    assert post["responses"]["201"]
    refute post["responses"]["200"]
  end

  test "openapi version field is 3.1.x", %{spec: spec} do
    assert spec["openapi"] =~ ~r/^3\.1\.\d+$/
  end

  test "every operation carries method, operationId, and responses", %{spec: spec} do
    valid_methods = ~w(get put post delete patch head options trace)

    for {path, item} <- spec["paths"], {method, op} <- item do
      assert method in valid_methods, "#{path} has non-HTTP method #{method}"

      assert is_binary(op["operationId"]) and op["operationId"] != "",
             "#{method} #{path} missing operationId"

      assert is_map(op["responses"]) and map_size(op["responses"]) > 0,
             "#{method} #{path} missing responses"

      # Every response entry is either an inline object or a $ref.
      for {status, resp} <- op["responses"] do
        assert is_map(resp), "#{method} #{path} response #{status} is not an object"

        assert Map.has_key?(resp, "$ref") or Map.has_key?(resp, "description"),
               "#{method} #{path} response #{status} lacks $ref/description"
      end
    end
  end

  test "every operationId is unique across the document", %{spec: spec} do
    ids =
      spec["paths"]
      |> Map.values()
      |> Enum.flat_map(&Map.values/1)
      |> Enum.map(& &1["operationId"])

    assert length(ids) == length(Enum.uniq(ids)),
           "duplicate operationIds: #{inspect(ids -- Enum.uniq(ids))}"
  end

  # ── Enumeration parity: spec surface == live manifest route surface ─────────
  #
  # The honest gate. A CLI command maps to an HTTP ROUTE (method + path
  # template); several sugar commands legitimately share one route (all the
  # mutate verbs POST /v1/data/mutate/:dataset), and OpenAPI keys operations by
  # (path, method) — so the true unit of parity is the DISTINCT ROUTE, flat and
  # its scoped `/w/../p/../` mirror, NOT the command. We derive the route set
  # straight from the manifest and assert the spec enumerates exactly it: no
  # route dropped (a registered endpoint missing from the published spec), no
  # phantom path invented. Non-vacuous: the surface is pinned to be large.

  test "spec operations equal the live manifest route surface (count + set)", %{
    spec: spec,
    manifest: manifest
  } do
    manifest_routes = manifest_route_set(manifest["commands"])
    spec_routes = spec_route_set(spec)

    # Guard against a vacuous pass on an empty/cold manifest.
    assert MapSet.size(manifest_routes) > 50,
           "manifest route surface implausibly small (#{MapSet.size(manifest_routes)})"

    missing = MapSet.difference(manifest_routes, spec_routes)
    extra = MapSet.difference(spec_routes, manifest_routes)

    assert MapSet.equal?(manifest_routes, spec_routes),
           "route surface drift.\n  missing from spec: #{inspect(MapSet.to_list(missing))}\n" <>
             "  extra in spec: #{inspect(MapSet.to_list(extra))}"

    # Count parity: one OpenAPI operation per distinct route.
    op_count = spec["paths"] |> Map.values() |> Enum.map(&map_size/1) |> Enum.sum()

    assert op_count == MapSet.size(manifest_routes),
           "operation count #{op_count} != distinct manifest routes #{MapSet.size(manifest_routes)}"
  end

  # {method, openapi_path} for every command's flat route + scoped mirror (the
  # scoped spelling alone for a scoped_* tier).
  defp manifest_route_set(commands) do
    commands
    |> Enum.flat_map(fn cmd ->
      method = cmd |> get_in(["http", "method"]) |> to_string() |> String.downcase()
      template = get_in(cmd, ["http", "path_template"])
      flat = {method, to_openapi_path(template)}

      case Map.get(cmd, "scoped_prefix") do
        prefix when is_binary(prefix) and prefix != "" ->
          scoped = {method, to_openapi_path(prefix <> template)}
          # A scoped tier is mounted only under its prefix: no flat route.
          if String.starts_with?(cmd["auth_tier"], "scoped_"),
            do: [scoped],
            else: [flat, scoped]

        _ ->
          [flat]
      end
    end)
    |> MapSet.new()
  end

  defp spec_route_set(spec) do
    for {path, item} <- spec["paths"], {method, _op} <- item, into: MapSet.new() do
      {method, path}
    end
  end

  # Mirror of OpenApi.openapi_path/1: `:placeholder` → `{placeholder}`.
  defp to_openapi_path(template) do
    Regex.replace(~r/:([a-zA-Z_][a-zA-Z0-9_]*)/, template, "{\\1}")
  end

  test "path placeholders become required path params", %{spec: spec} do
    op = get_in(spec, ["paths", "/v1/data/doc/{dataset}/{type}/{doc_id}", "get"])
    assert op, "expected the doc.get operation to be present"

    path_params =
      op["parameters"]
      |> Enum.filter(&(&1["in"] == "path"))
      |> Enum.map(& &1["name"])
      |> MapSet.new()

    assert MapSet.subset?(MapSet.new(["dataset", "type", "doc_id"]), path_params)

    assert Enum.all?(op["parameters"], fn p -> p["in"] in ["path", "query"] end)
    assert Enum.all?(op["parameters"], fn p -> p["in"] != "path" or p["required"] == true end)
  end

  # Plugins-off: asserts on what enabled plugins contribute (registry, schemas, desk nodes, manifest commands)
  @tag :requires_plugins
  test "task.ready exposes an optional integer offset query parameter", %{spec: spec} do
    parameters = get_in(spec, ["paths", "/v1/tasks/ready", "get", "parameters"])

    offset = Enum.find(parameters, &(&1["in"] == "query" and &1["name"] == "offset"))

    assert offset
    assert offset["required"] == false
    assert offset["schema"]["type"] == "integer"
  end

  # Plugins-off: asserts on what enabled plugins contribute (registry, schemas, desk nodes, manifest commands)
  @tag :requires_plugins
  test "task.ready exposes an optional closure order query parameter", %{spec: spec} do
    parameters = get_in(spec, ["paths", "/v1/tasks/ready", "get", "parameters"])
    order = Enum.find(parameters, &(&1["in"] == "query" and &1["name"] == "order"))

    assert order
    assert order["required"] == false
    assert order["schema"]["type"] == "string"
  end

  test "anon (none-tier) ops carry empty security; gated ops require bearer", %{spec: spec} do
    get_doc = get_in(spec, ["paths", "/v1/data/doc/{dataset}/{type}/{doc_id}", "get"])
    mutate = get_in(spec, ["paths", "/v1/data/mutate/{dataset}", "post"])

    assert get_doc["security"] == []
    assert get_doc["x-barkpark-scope"] == "none"

    assert mutate["security"] == [%{"bearerAuth" => []}]
    assert mutate["x-barkpark-scope"] == "write"
  end

  test "writes get a requestBody; reads do not", %{spec: spec} do
    mutate = get_in(spec, ["paths", "/v1/data/mutate/{dataset}", "post"])
    get_doc = get_in(spec, ["paths", "/v1/data/doc/{dataset}/{type}/{doc_id}", "get"])

    assert is_map(mutate["requestBody"])
    refute Map.has_key?(get_doc, "requestBody")
  end

  # scaffy-backlog-doc-patch-file-flag. request_body/2 retypes a body as an
  # `application/octet-stream` binary upload when the command declares a
  # `file`-typed flag. That rule is right for a RAW upload (media bytes,
  # doc.mutate's NDJSON payload) and wrong for the document mutations, where
  # the CLI reads the file client-side and folds its JSON into the mutation
  # envelope. POST /v1/data/mutate/{dataset} accepts JSON and only JSON, so
  # declaring `--file` on doc.patch must not move its media type.
  #
  # Without the `mutation_op` guard in OpenApi.request_body/2 this test reds
  # the moment doc.patch declares the flag — which is exactly the descriptor
  # regression it exists to refuse.
  test "a mutation command's --file does not retype its JSON body as a binary upload",
       %{spec: spec, manifest: manifest} do
    patch =
      manifest["commands"]
      |> Enum.find(&(&1["id"] == "doc.patch"))

    # Precondition: the subject really does declare a file flag, or this test
    # asserts nothing.
    assert Enum.any?(patch["flags"], &(&1["type"] == "file")),
           "doc.patch declares no file flag — this test would be vacuous"

    assert patch["mutation_op"] == "patch"

    mutate = get_in(spec, ["paths", "/v1/data/mutate/{dataset}", "post"])
    content = mutate["requestBody"]["content"]

    assert Map.has_key?(content, "application/json"),
           "POST /v1/data/mutate/{dataset} lost its application/json body: #{inspect(Map.keys(content))}"

    refute Map.has_key?(content, "application/octet-stream")
    assert content["application/json"]["schema"]["$ref"] == "#/components/schemas/Document"

    # And the declaration moved neither authorization nor the operation.
    assert mutate["operationId"] == "doc.patch"
    assert mutate["x-barkpark-scope"] == "write"
  end

  # The control for the arm above: a command whose `--file` IS the raw wire
  # body keeps its octet-stream typing. If this ever fails together with the
  # arm above, the guard was written as a blanket rule rather than a
  # discriminator.
  test "a genuine raw-upload file flag still types the body as octet-stream", %{
    manifest: manifest
  } do
    upload =
      manifest["commands"]
      |> Enum.find(&(&1["id"] == "doc.mutate"))

    assert upload, "doc.mutate is not in the manifest"
    assert Enum.any?(upload["flags"], &(&1["type"] == "file"))
    refute upload["mutation_op"], "doc.mutate gained a mutation_op — this control is now vacuous"

    spec = OpenApi.spec(%{manifest | "commands" => [upload]})
    post = get_in(spec, ["paths", "/v1/data/mutate/{dataset}", "post"])

    assert Map.has_key?(post["requestBody"]["content"], "application/octet-stream")
    refute Map.has_key?(post["requestBody"]["content"], "application/json")
  end

  # task-5a889361f1a2ebd6. request_body/2 read body fields from the command's
  # ARGS only, so a write command's flags reached neither the query string
  # (GET/HEAD only) nor the body description. chat.update_session, whose whole
  # body is five flags, was described as a bare "Request body.", and a new
  # repeatable flag on chat.send_message left the artifact unchanged — the
  # drift gate could not see a body-flag change at all.
  # Plugins-off: studio_chat mounts the chat routes the example is drawn from
  @tag :requires_plugins
  test "a write command's flags are named as body fields; a repeatable one as an array",
       %{spec: spec} do
    update = get_in(spec, ["paths", "/v1/chat/sessions/{id}", "patch"])
    assert update["operationId"] == "chat.update_session"

    assert update["requestBody"]["description"] ==
             "Request body fields: draft, mode, model_choice, effort_choice, title."

    send = get_in(spec, ["paths", "/v1/chat/sessions/{id}/messages", "post"])
    assert send["operationId"] == "chat.send_message"

    assert send["requestBody"]["description"] ==
             "Request body fields: content, attachments (array)."
  end

  # task-24937c842104d1a4: the send answers 202 with the row it stored. id and
  # seq are optional: a turn that runs without a stored row names none.
  @tag :requires_plugins
  test "chat.send_message declares its 202 with the stored row's id and seq", %{spec: spec} do
    responses = get_in(spec, ["paths", "/v1/chat/sessions/{id}/messages", "post", "responses"])
    refute Map.has_key?(responses, "200")

    schema = get_in(responses, ["202", "content", "application/json", "schema"])
    assert schema["required"] == ["accepted"]
    assert Map.keys(schema["properties"]) == ["accepted", "id", "seq"]
    assert schema["properties"]["id"]["type"] == "integer"
    assert schema["properties"]["seq"]["type"] == "integer"
  end

  # The control: the flags the CLI consumes itself (`file` is the body, `set`
  # folds arbitrary key=value fields in, `quiet`/`all` never leave the client)
  # are not body fields, so they must not be named as ones.
  test "client-consumed flags (file, set, quiet, all) are not named as body fields", %{
    manifest: manifest
  } do
    patch = Enum.find(manifest["commands"], &(&1["id"] == "doc.patch"))
    flag_names = Enum.map(patch["flags"], & &1["name"])
    assert "file" in flag_names and "set" in flag_names, "doc.patch lost file/set — vacuous"

    spec = OpenApi.spec(%{manifest | "commands" => [patch]})

    desc =
      get_in(spec, ["paths", "/v1/data/mutate/{dataset}", "post", "requestBody", "description"])

    assert desc == "Request body fields: type, id."
  end

  test "scoped commands emit a /w/.../p/... mirror path", %{spec: spec} do
    scoped =
      get_in(spec, [
        "paths",
        "/w/{workspace_slug}/p/{project_slug}/v1/data/doc/{dataset}/{type}/{doc_id}",
        "get"
      ])

    assert scoped, "expected a scoped mirror for doc.get"
    assert scoped["operationId"] == "doc.get.scoped"

    names = scoped["parameters"] |> Enum.map(& &1["name"]) |> MapSet.new()
    assert MapSet.subset?(MapSet.new(["workspace_slug", "project_slug"]), names)
  end

  test "every gated op references the rate-limit + auth error responses", %{spec: spec} do
    mutate = get_in(spec, ["paths", "/v1/data/mutate/{dataset}", "post"])

    assert mutate["responses"]["401"]["$ref"] == "#/components/responses/Unauthorized"
    assert mutate["responses"]["429"]["$ref"] == "#/components/responses/RateLimited"
    assert mutate["responses"]["422"]["$ref"] == "#/components/responses/ValidationFailed"
  end

  # task-4f5bd0d01b878d81: bp reads Idempotency-Committed off a mutate 5xx, so
  # the spec declares it as a response header there, and nowhere else.
  test "the mutate route declares Idempotency-Committed on its 5XX response", %{spec: spec} do
    for path <- [
          "/v1/data/mutate/{dataset}",
          "/w/{workspace_slug}/p/{project_slug}/v1/data/mutate/{dataset}"
        ] do
      responses = get_in(spec, ["paths", path, "post", "responses"])
      header = get_in(responses, ["5XX", "headers", "Idempotency-Committed"])
      assert header["schema"]["enum"] == ["true"], "POST #{path} lacks the header"

      for {status, resp} <- responses, status != "5XX" do
        refute get_in(resp, ["headers", "Idempotency-Committed"]),
               "POST #{path} declares Idempotency-Committed on #{status}"
      end
    end

    for {path, item} <- spec["paths"],
        not String.ends_with?(path, "/v1/data/mutate/{dataset}"),
        {_method, op} <- item,
        {_status, resp} <- op["responses"] || %{} do
      refute get_in(resp, ["headers", "Idempotency-Committed"]),
             "#{path} declares Idempotency-Committed; only the mutate batch marks it"
    end
  end

  test "shared RateLimited response documents the Retry-After header", %{spec: spec} do
    rl = get_in(spec, ["components", "responses", "RateLimited"])
    assert rl["headers"]["Retry-After"]["schema"]["type"] == "integer"
  end

  test "Error schema enum matches the live Content.Errors code table (drift guard)", %{spec: spec} do
    enum =
      spec
      |> get_in([
        "components",
        "schemas",
        "Error",
        "properties",
        "error",
        "properties",
        "code",
        "enum"
      ])
      |> MapSet.new()

    assert MapSet.equal?(Errors.known_codes(), enum),
           "Error.code enum drifted from Content.Errors.known_codes/0"
  end

  test "spec/0 builds without raising (admin superset)" do
    assert %{"openapi" => "3.1.0"} = OpenApi.spec()
  end

  # ── Regeneration discipline (task-openapi-drift-chronic) ──────────────────
  #
  # The CI drift gate (.github/workflows/elixir.yml, "OpenAPI drift check")
  # only reports that the committed bytes differ. These asserts are why that is
  # a fair demand rather than mystery noise:
  #
  #   * generation is byte-DETERMINISTIC, so a reported diff is always the
  #     author's own change and never run-to-run jitter — "just regenerate and
  #     commit" is a winnable instruction;
  #   * the two edit shapes that historically drifted `main` — adding a plugin
  #     route, and changing one command's help text — each provably MOVE the
  #     artifact bytes, so the gate cannot be satisfied by luck.
  #
  # If the determinism assert ever fails, the NONDETERMINISM is the bug. Fix
  # the ordering/timestamp source in the generator; do not relax the gate.

  @regen_command "cd api && mix barkpark.openapi"

  # Byte-for-byte what `Mix.Tasks.Barkpark.Openapi` writes to docs/openapi.json.
  # Kept in step with that task: same encoder, same pretty flag, same trailing
  # newline. A divergence here would make these asserts prove the wrong thing.
  defp artifact_bytes(spec), do: Jason.encode!(spec, pretty: true) <> "\n"

  test "generation is byte-deterministic: two builds of one tree encode identically" do
    assert artifact_bytes(OpenApi.spec()) == artifact_bytes(OpenApi.spec()),
           "docs/openapi.json generation is NOT deterministic — `#{@regen_command}` " <>
             "produces different bytes on consecutive runs of an unchanged tree, so " <>
             "the CI drift gate is unwinnable. Find the nondeterministic source " <>
             "(map/registry ordering, a timestamp, an absolute path) and fix it."
  end

  test "adding a route moves the artifact bytes (the drift gate has teeth)", %{
    manifest: manifest
  } do
    [seed | _] = manifest["commands"]

    added =
      seed
      |> Map.put("id", "drifttest.probe")
      |> Map.put("noun", "drifttest")
      |> Map.put("verb", "probe")
      |> Map.put("http", %{"method" => "GET", "path_template" => "/v1/drifttest/probe"})
      |> Map.delete("scoped_prefix")

    mutated = Map.put(manifest, "commands", manifest["commands"] ++ [added])

    assert Map.has_key?(OpenApi.spec(mutated)["paths"], "/v1/drifttest/probe"),
           "a manifest command did not reach the descriptor at all"

    refute artifact_bytes(OpenApi.spec(mutated)) == artifact_bytes(OpenApi.spec(manifest)),
           "adding a route left docs/openapi.json byte-identical — the drift gate " <>
             "would happily let an undocumented public route merge"
  end

  test "editing a command's help text moves the artifact bytes (the drift gate has teeth)",
       %{manifest: manifest} do
    [seed | rest] = manifest["commands"]
    edited = Map.put(seed, "summary", Map.get(seed, "summary", "") <> " (edited)")
    mutated = Map.put(manifest, "commands", [edited | rest])

    refute artifact_bytes(OpenApi.spec(mutated)) == artifact_bytes(OpenApi.spec(manifest)),
           "a one-word command-summary edit left docs/openapi.json byte-identical — " <>
             "this is the exact edit shape that drifted main on 2026-07-13, so the " <>
             "gate must be able to see it"
  end

  # ── The artifact must carry NO per-commit / per-build value ────────────────
  #
  # WHY THE DETERMINISM ASSERT ABOVE CANNOT SEE THIS CLASS OF BUG.
  #
  # `artifact_bytes(spec()) == artifact_bytes(spec())` is two calls in ONE
  # process in ONE build. Every per-build value — `BuildInfo.version/0`,
  # `BuildInfo.commit/0`, `BuildInfo.built_at/0` — is a module attribute frozen
  # at COMPILE time, so it is a constant within that process and the assert
  # passes with a happy green while the artifact is nondeterministic ACROSS
  # COMMITS. That is exactly how #19384 sailed past it: it pointed
  # `server.version` at `BuildInfo.version/0` ("A.B.C.D", D = commits since the
  # vA.B.C tag) and `info/1` read `server["version"]`, so `info.version` moved
  # on every commit ANYWHERE in the repo. CI generates from `refs/pull/N/merge`
  # — one commit beyond the PR head — so no committed byte sequence could
  # reproduce it, and the drift gate would have been unwinnable for every open
  # PR. Measured at the time: head 0.2.26.3824, main 0.2.26.3821, merge 3825.
  #
  # The assert that CAN see it is source-shaped, not repetition-shaped: name the
  # deterministic source, assert the artifact equals it, and sweep the whole
  # document for anything a build could have injected.

  # Every build-identity value, by the name a failure should print.
  defp build_identity_values do
    Barkpark.BuildInfo.info()
    |> Enum.reject(fn {_k, v} -> v == "unknown" end)
    |> Enum.map(fn {k, v} -> {"BuildInfo." <> k, v} end)
  end

  # Every string leaf of the artifact, keys included (a build value could land
  # in either position).
  defp string_leaves(%{} = map) do
    Enum.flat_map(map, fn {k, v} -> string_leaves(k) ++ string_leaves(v) end)
  end

  defp string_leaves(list) when is_list(list), do: Enum.flat_map(list, &string_leaves/1)
  defp string_leaves(s) when is_binary(s), do: [s]
  defp string_leaves(_other), do: []

  defp app_vsn do
    case Application.spec(:barkpark, :vsn) do
      vsn when is_list(vsn) -> List.to_string(vsn)
      other -> flunk("the :barkpark app has no vsn to compare against: #{inspect(other)}")
    end
  end

  test "info.version is the deterministic app vsn, never a build-derived value" do
    version = OpenApi.spec()["info"]["version"]

    assert version == app_vsn(),
           "docs/openapi.json's info.version must be the mix.exs app vsn " <>
             "(#{app_vsn()}), the one version source with NO build-environment " <>
             "input — no `git describe`, no BARKPARK_BUILD_VERSION, no file " <>
             "outside the Mix project. Got #{inspect(version)}."

    refute version == Barkpark.BuildInfo.version(),
           "info.version is BuildInfo.version/0 — the RUNNING RELEASE. That is " <>
             "the right value for /v1/capabilities and a gate-breaker here: it " <>
             "carries D (commits since the vA.B.C tag) and moves on every commit " <>
             "anywhere in the repo, so the OpenAPI drift check can never be " <>
             "satisfied by any committed bytes."

    refute version =~ ~r/^\d+\.\d+\.\d+\.\d+$/,
           "info.version has the A.B.C.D build shape (#{inspect(version)}); D is " <>
             "a commit COUNT, which is not a property of the API surface."
  end

  test "no value anywhere in the artifact is a build identity (whole-document sweep)" do
    identities = build_identity_values()

    refute identities == [],
           "every BuildInfo value degraded to \"unknown\", so this sweep would " <>
             "have nothing to look for and would pass vacuously"

    leaves = string_leaves(OpenApi.spec())

    # POSITIVE CONTROL: the sweep must be able to FIND a planted value. Plant
    # each build identity in a nested position of a copy of the artifact and
    # assert the same walker reports it — otherwise an empty or broken walker
    # would make the real sweep below pass by seeing nothing.
    for {name, value} <- identities do
      planted =
        OpenApi.spec()
        |> put_in(["info", "x-plant-control"], %{"nested" => [%{"deep" => value}]})
        |> string_leaves()

      assert value in planted,
             "the leaf walker did not find a DELIBERATELY planted #{name} " <>
               "(#{inspect(value)}) — the sweep below proves nothing"
    end

    for {name, value} <- identities do
      refute value in leaves,
             "docs/openapi.json carries #{name} = #{inspect(value)}. Every " <>
               "BuildInfo value is per-build (a commit count, a sha, a compile " <>
               "timestamp), so committing it makes the CI drift gate unwinnable: " <>
               "CI generates from refs/pull/N/merge, a commit no author can hold."
    end
  end

  test "spec/1 does not propagate the manifest's server.version into the artifact", %{
    manifest: manifest
  } do
    # The exact coupling #19384 introduced, staged directly: a manifest whose
    # server.version is a build-shaped value. The artifact must be blind to it.
    planted = "9.9.9.4242"
    mutated = put_in(manifest, ["server", "version"], planted)

    assert get_in(mutated, ["server", "version"]) == planted,
           "the mutation did not take — this test would prove nothing"

    spec = OpenApi.spec(mutated)

    assert spec["info"]["version"] == app_vsn()

    refute artifact_bytes(spec) =~ planted,
           "the artifact carries the manifest's server.version (#{planted}). " <>
             "server.version is the RUNNING RELEASE (Barkpark.BuildInfo) and " <>
             "moves per commit; docs/openapi.json must not be derived from it."

    assert artifact_bytes(spec) == artifact_bytes(OpenApi.spec(manifest)),
           "changing only server.version moved the artifact bytes — the checked-in " <>
             "descriptor is coupled to the running release"
  end
end
