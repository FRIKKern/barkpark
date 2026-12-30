defmodule Barkpark.Api.OpenApi do
  @moduledoc """
  Emit an OpenAPI 3.1 document for the `/v1` CMS surface, GENERATED from the
  same capabilities manifest the CLI/MCP/SDK already consume
  (`Barkpark.Plugins.Capabilities`) — so the published spec can never drift
  from the routes.

  ## Why transform the manifest instead of annotating controllers

  Coolify generates its `openapi.yaml` from `swagger-php` attributes scattered
  across every controller (`app/Http/Controllers/Api/OpenApi.php` holds the
  shared response components; each action carries `#[OA\...]` attributes).
  Barkpark already has a richer machine-readable source — the
  registry-assembled manifest, which carries `http.method`, `path_template`,
  `auth_tier`, `args`, `flags`, `id` (→ `operationId`) and `noun` (→ tag) per
  command — so we fold THAT into OpenAPI paths/operations. One generator, zero
  per-controller macros, and it reuses work already done for the CLI.

  ## Pure-ish

  `spec/1` is pure given a manifest map. `spec/0` builds the ADMIN-tier manifest
  with `project: false` — the un-projected superset — so the published doc lists
  EVERY operation regardless of the reader's token. An OpenAPI document is a
  catalogue of the surface, not a per-caller view; the existence-hiding
  projection stays a `/v1/capabilities` runtime concern.

  The §9 error table (`Barkpark.Content.Errors`) is the single source for the
  `Error` schema enum — the generator reads `Content.Errors.known_codes/0` so a
  code added to the runtime is reflected in the spec without a second edit.
  """

  alias Barkpark.Content.Errors
  alias Barkpark.Plugins.{Capabilities, Registry}

  @openapi_version "3.1.0"

  @doc """
  Build the OpenAPI 3.1 spec for the full CMS surface (admin superset).

  Uses `project: false` so the spec is the complete catalogue — every
  operation, not just those visible to a given tier.
  """
  @spec spec() :: map()
  def spec do
    manifest = Capabilities.manifest("admin", project: false)

    plugins =
      Enum.reduce(Registry.all(), %{operations: %{}, schemas: %{}}, fn %{module: mod}, acc ->
        if Code.ensure_loaded?(mod) and function_exported?(mod, :openapi, 0) do
          Map.merge(acc, mod.openapi(), fn _key, base, plugin -> Map.merge(base, plugin) end)
        else
          acc
        end
      end)

    build_spec(manifest, plugins)
  end

  @doc """
  Transform a capabilities manifest map into an OpenAPI 3.1 document. Pure.
  """
  @spec spec(map()) :: map()
  def spec(%{} = manifest), do: build_spec(manifest, %{operations: %{}, schemas: %{}})

  defp build_spec(manifest, plugins) do
    server = Map.get(manifest, "server", %{})

    commands =
      Enum.map(Map.get(manifest, "commands", []), fn cmd ->
        Map.put(cmd, "openapi", Map.get(plugins.operations, cmd["id"], %{}))
      end)

    nouns = Map.get(manifest, "nouns", [])

    %{
      "openapi" => @openapi_version,
      "info" => info(server),
      "servers" => servers(server),
      "tags" => tags(nouns),
      "paths" => paths(commands),
      "components" => %{
        "securitySchemes" => security_schemes(),
        "responses" => shared_error_responses(),
        "schemas" => Map.merge(shared_schemas(), plugins.schemas)
      }
    }
  end

  # ── Document metadata ──────────────────────────────────────────────────────

  defp info(server) do
    name = Map.get(server, "name", "barkpark")

    %{
      "title" => "#{name} CMS API",
      "version" => document_version(),
      "description" =>
        "The Barkpark headless-CMS `/v1` REST surface, generated from the " <>
          "capabilities manifest served at `GET /v1/capabilities`. Auth is a " <>
          "bearer token (`Authorization: Bearer <token>`); the minimum required " <>
          "permission for each operation is annotated as `x-barkpark-scope`."
    }
  end

  # THE DOCUMENT'S VERSION, DELIBERATELY NOT THE RUNNING RELEASE.
  #
  # This used to read the manifest's `server.version`, which was itself the
  # mix.exs app vsn — so the value was deterministic by coincidence. On
  # 2026-09-20 `server.version` became `Barkpark.BuildInfo.version/0`
  # ("A.B.C.D", D = commits since the vA.B.C tag) so that `/v1/capabilities`
  # reports the RUNNING RELEASE, which is right for a live endpoint and fatal
  # for a checked-in artifact: D moves on EVERY commit anywhere in the repo, and
  # CI generates from `refs/pull/N/merge` — one commit beyond the PR head — so
  # NO committed byte sequence can reproduce what the drift gate computes.
  # (Measured: PR head 0.2.26.3824, origin/main 0.2.26.3821, merge ref
  # 0.2.26.3825.) Every other open PR would have gone red too.
  #
  # So the artifact reads the app vsn DIRECTLY, and the live endpoint keeps its
  # build identity. The app vsn is the one candidate with no build-environment
  # input at all: no `git describe`, no `BARKPARK_BUILD_VERSION` env override,
  # no file outside this Mix project — the VERSION file is read through
  # BuildInfo, whose env tier OUTRANKS it, so routing the artifact through
  # VERSION would leave an operator's environment able to move these bytes.
  # An OpenAPI document version is a document version; the SURFACE's version is
  # `api_version` and the paths themselves.
  #
  # Guarded by "info.version is the deterministic app vsn, never a build-derived
  # value" in `test/barkpark/api/openapi_test.exs`.
  defp document_version do
    case Application.spec(:barkpark, :vsn) do
      vsn when is_list(vsn) -> List.to_string(vsn)
      _ -> "0.0.0"
    end
  end

  defp servers(server) do
    [%{"url" => Map.get(server, "base_url", "http://localhost:4000")}]
  end

  defp tags(nouns) do
    nouns
    |> Enum.map(fn noun ->
      %{"name" => Map.get(noun, "name"), "description" => Map.get(noun, "summary", "")}
    end)
    |> Enum.reject(&is_nil(&1["name"]))
  end

  # ── Paths ──────────────────────────────────────────────────────────────────

  # Each manifest command yields one OpenAPI operation at its flat path, plus a
  # second operation at the scoped `/w/{workspace_slug}/p/{project_slug}/...`
  # mirror when the command declares a `scoped_prefix` (so the doc documents
  # both the flat and tenant-scoped forms the router actually serves). A
  # scoped-tier command yields the scoped operation only.
  defp paths(commands) do
    commands
    |> Enum.flat_map(&path_entries/1)
    |> Enum.group_by(fn {path, _method, _op} -> path end)
    |> Map.new(fn {path, entries} ->
      {path, Map.new(entries, fn {_path, method, op} -> {method, op} end)}
    end)
  end

  # A scoped tier's route is mounted ONLY under its `scoped_prefix`, so the
  # spec documents that spelling alone: a flat one would be a door no route
  # serves. bp's BuildURL composes the prefix for the same tiers
  # (internal/manifest/url.go `isScopedTier`).
  @scoped_tiers ~w(scoped_admin scoped_read scoped_write)

  defp path_entries(cmd) do
    method = cmd |> get_in(["http", "method"]) |> to_string() |> String.downcase()
    template = get_in(cmd, ["http", "path_template"])

    flat = {openapi_path(template), method, operation(cmd, template)}

    case Map.get(cmd, "scoped_prefix") do
      prefix when is_binary(prefix) and prefix != "" ->
        scoped_template = prefix <> template
        scoped = {openapi_path(scoped_template), method, operation(cmd, scoped_template)}
        if Map.get(cmd, "auth_tier") in @scoped_tiers, do: [scoped], else: [flat, scoped]

      _ ->
        [flat]
    end
  end

  # `:placeholder` → `{placeholder}` — the OpenAPI path-templating form.
  defp openapi_path(template) do
    Regex.replace(~r/:([a-zA-Z_][a-zA-Z0-9_]*)/, template, "{\\1}")
  end

  defp operation(cmd, template) do
    tier = Map.get(cmd, "auth_tier", "admin")

    %{
      "operationId" => operation_id(cmd, template),
      "summary" => Map.get(cmd, "summary", ""),
      "tags" => [Map.get(cmd, "noun")] |> Enum.reject(&is_nil/1),
      "security" => security_for(tier),
      "x-barkpark-scope" => tier,
      "parameters" => parameters(cmd, template),
      "responses" => responses_for(cmd, template) |> maybe_committed_fault(template)
    }
    |> maybe_put_request_body(cmd, template)
    |> merge_plugin_operation(cmd["openapi"])
  end

  defp merge_plugin_operation(operation, plugin) do
    case Map.pop(plugin, "parameters") do
      {nil, overrides} ->
        Map.merge(operation, overrides)

      {query_params, overrides} ->
        params = Enum.reject(operation["parameters"], &(&1["in"] == "query"))
        operation |> Map.put("parameters", params ++ query_params) |> Map.merge(overrides)
    end
  end

  # The flat path uses the bare command id (`doc.get`); the scoped mirror gets a
  # suffix so operationIds stay unique across the two paths.
  defp operation_id(cmd, template) do
    base = Map.get(cmd, "id", "operation")
    if String.starts_with?(template, "/w/"), do: base <> ".scoped", else: base
  end

  # ── Parameters ─────────────────────────────────────────────────────────────

  defp parameters(cmd, template) do
    placeholders = path_placeholders(template)
    args = Map.get(cmd, "args", []) || []
    flags = Map.get(cmd, "flags", []) || []
    method = cmd |> get_in(["http", "method"]) |> to_string() |> String.upcase()

    path_params = Enum.map(placeholders, &path_param/1)

    # A declared arg/flag whose name is NOT a path placeholder becomes a query
    # param on reads (GET/HEAD); on writes it rides the request body instead.
    query_source = if method in ~w(GET HEAD), do: args ++ flags, else: []

    query_params =
      query_source
      |> Enum.reject(fn item -> Map.get(item, "name") in placeholders end)
      |> Enum.map(&query_param/1)

    idempotency_param(template, method) ++ path_params ++ query_params
  end

  # ── Idempotency-Key ────────────────────────────────────────────────────────
  #
  # DECLARED, because an undeclared dedup door is a door nobody uses. The
  # `Idempotency-Key` header is server-honoured ONLY where
  # `BarkparkWeb.Plugs.Idempotency` is actually mounted — the data writes in
  # `pipe_through(... :idempotent)` (router.ex `scope "/v1/data"`) and every
  # route under `pipe_through(:scoped_mutate)`, and the chat send, via a
  # `plug ... when action == :create_message` in ChatController. Every mount
  # binds the request.
  # Advertising it on every write would be a LIE: a POST to a route
  # without the plug accepts the header and silently dedups nothing, which is
  # strictly worse than not offering it, because the caller then trusts a retry
  # that double-applies.
  #
  # So the allowlist below mirrors the router, not the method. If you mount the
  # plug on another pipeline, add its path template here — and if you REMOVE it
  # from one, remove the template, or the spec starts promising dedup the server
  # does not do. `openapi_idempotent_routes_test.exs` re-derives this list from
  # router.ex and reds on either drift.
  #
  # A template matches as a SUFFIX. The data writes are listed flat, because
  # both spellings run the plug. The papers writes are routed ONLY under
  # `:scoped_mutate`, so they are listed with the scoped prefix: the manifest
  # also documents a flat spelling of them, and no route serves it.
  @scoped "/w/:workspace_slug/p/:project_slug"
  @idempotent_templates [
    "/v1/data/publish-review/:dataset",
    "/v1/data/mutate/:dataset",
    # @sanity/client's spelling of the scoped mutate (no flat route serves it).
    "/v:api_version/data/mutate/:dataset",
    # Sanity's Actions API, on the same scoped pipeline.
    "/v:api_version/data/actions/:dataset",
    "/v1/data/doc/:dataset/:type/:doc_id/ops",
    "/v1/data/doc/:dataset/:type/:doc_id/fields/:field/ops",
    "/v1/data/disconnect/:dataset/:doc_id",
    @scoped <> "/v1/papers/:slug/masters",
    @scoped <> "/v1/papers/:slug/masters/:master_id/insert",
    @scoped <> "/v1/papers/:slug/masters/blocks/:block_id/pin",
    @scoped <> "/v1/papers/:slug/masters/blocks/:block_id/detach",
    @scoped <> "/v1/papers/:slug/ops",
    "/v1/chat/sessions/:id/messages"
  ]

  # Templates whose mount binds the request (query and body) into the key
  # (`bind_request: true`), so the spec also states the 422. Every mount binds:
  # the plug's `init/1` refuses an unbound one.
  @request_bound_templates @idempotent_templates

  @doc """
  Does the spec declare `Idempotency-Key` on a write to this router path
  template? A data write's scoped mirror (`/w/:workspace_slug/p/:project_slug`
  + the flat template) rides `:scoped_mutate`, which mounts the same plug, so
  both spellings of an allowlisted data route count.
  """
  @spec idempotent?(String.t()) :: boolean()
  def idempotent?(template),
    do: Enum.any?(@idempotent_templates, &String.ends_with?(template, &1))

  defp idempotency_param(template, method) when method in ~w(POST PUT PATCH DELETE) do
    if idempotent?(template) do
      [
        %{
          "name" => "Idempotency-Key",
          "in" => "header",
          "required" => false,
          "description" =>
            "Opaque client-generated key that makes this write safe to retry. " <>
              "The FIRST request carrying a given key executes; a later request with " <>
              "the same key replays that original response byte-for-byte (with " <>
              "`Idempotency-Replay: true`) instead of applying the mutation again — so " <>
              "a client whose request timed out can retry without double-filing. A " <>
              "concurrent request holding the same key is refused 409 " <>
              "`idempotency_key_in_use`; the handler never runs twice. Keys are scoped " <>
              "to the presenting token AND the request path, so two tenants cannot " <>
              "collide on one key, and they expire after 24h. Generate ONE key per " <>
              "logical operation and reuse it across that operation's retries — a fresh " <>
              "key per attempt is exactly the double-write this header prevents." <>
              request_bound_note(template),
          "schema" => %{"type" => "string"}
        }
      ]
    else
      []
    end
  end

  defp idempotency_param(_template, _method), do: []

  defp request_bound_note(template) do
    if Enum.any?(@request_bound_templates, &String.ends_with?(template, &1)),
      do:
        " On this route the key is also bound to the request (query string and " <>
          "body): the same key with a different request is refused 422 " <>
          "`idempotency_key_reused`, and a " <> fault_note(template),
      else: ""
  end

  # Only the mutate batch marks its key committed (Barkpark.Idempotency).
  defp marks_committed?(template), do: String.ends_with?(template, "/v1/data/mutate/:dataset")

  defp fault_note(template) do
    if marks_committed?(template),
      do:
        "5xx answer is not remembered, so its retry runs, unless the write had " <>
          "already committed: then that 5xx carries `Idempotency-Committed: true`, " <>
          "is replayed with it, and nothing runs twice. If the server stopped after " <>
          "the commit and before any answer, the key answers 409 " <>
          "`idempotency_key_in_use` until it expires (24h): the write landed, so " <>
          "read it back rather than retrying under a new key.",
      else: "5xx answer is not remembered, so its retry runs."
  end

  defp path_placeholders(template) do
    Regex.scan(~r/:([a-zA-Z_][a-zA-Z0-9_]*)/, template)
    |> Enum.map(fn [_, name] -> name end)
  end

  defp path_param(name) do
    %{
      "name" => name,
      "in" => "path",
      "required" => true,
      "schema" => %{"type" => "string"}
    }
  end

  defp query_param(item) do
    %{
      "name" => Map.get(item, "name"),
      "in" => "query",
      "required" => Map.get(item, "required", false),
      "description" => Map.get(item, "summary", ""),
      "schema" => %{"type" => json_type(Map.get(item, "type", "string"))}
    }
  end

  # ── Request body ───────────────────────────────────────────────────────────

  defp maybe_put_request_body(op, cmd, template) do
    method = cmd |> get_in(["http", "method"]) |> to_string() |> String.upcase()

    if method in ~w(POST PUT PATCH) do
      Map.put(op, "requestBody", request_body(cmd, template))
    else
      op
    end
  end

  # The CLI reads --file as JSON; this route never accepts a binary upload.
  defp request_body(%{"id" => "bulldocs.create"}, _template) do
    %{
      "required" => true,
      "description" =>
        "Native Paper blocks and authoring metadata. The authoring wall validates description and weighted tags.",
      "content" => %{
        "application/json" => %{
          "schema" => %{
            "type" => "object",
            "required" => ["blocks"],
            "properties" => %{
              "blocks" => %{"type" => "array", "items" => %{"type" => "object"}},
              "title" => %{"type" => "string"},
              "description" => %{"type" => "string"},
              "tags" => %{"type" => "array", "items" => %{"type" => "object"}}
            }
          }
        }
      }
    }
  end

  defp request_body(%{"id" => "auth.create-token"}, _template) do
    %{
      "required" => false,
      "description" =>
        "For an admin seat, send workspace, name, and one expiry within 90 days. " <>
          "The login session must have completed recent MFA step-up or supply current_password.",
      "content" => %{
        "application/json" => %{
          "schema" => %{
            "type" => "object",
            "properties" => %{
              "workspace" => %{"type" => "string", "description" => "Workspace slug or ID."},
              "seat" => %{"type" => "string", "enum" => ["admin"]},
              "name" => %{"type" => "string"},
              "ttl_seconds" => %{"type" => "integer", "minimum" => 1},
              "expires_at" => %{"type" => "string", "format" => "date-time"},
              "current_password" => %{"type" => "string", "writeOnly" => true}
            },
            "not" => %{"required" => ["ttl_seconds", "expires_at"]}
          }
        }
      }
    }
  end

  # The recompute names its type in the path and reads no body.
  defp request_body(%{"id" => "schema.recompute"}, _template) do
    %{
      "required" => false,
      "description" => "No body is read; send none or an empty object.",
      "content" => %{
        "application/json" => %{
          "schema" => %{"type" => "object", "maxProperties" => 0}
        }
      }
    }
  end

  defp request_body(cmd, template) do
    placeholders = path_placeholders(template)
    flags = Map.get(cmd, "flags", []) || []
    file_flag? = Enum.any?(flags, fn f -> Map.get(f, "type") == "file" end)

    # scaffy-backlog-doc-patch-file-flag. A `file` flag alone does NOT make the
    # wire body a raw upload. For a command carrying `mutation_op` (doc.create,
    # doc.create-or-replace, doc.create-if-not-exists, doc.patch) the CLI READS
    # the file client-side and folds its JSON object into the mutation envelope
    # it posts — the request is `application/json` whether or not `--file` was
    # used. Without this guard, declaring the file flag on doc.patch silently
    # retyped POST /v1/data/mutate/{dataset} as an octet-stream binary upload in
    # the public descriptor, which is a lie about an endpoint that only ever
    # accepts JSON.
    raw_upload? = file_flag? and is_nil(Map.get(cmd, "mutation_op"))

    content =
      if raw_upload? do
        # `file`-typed flags are raw uploads (e.g. media bytes, mutation NDJSON).
        %{
          "application/octet-stream" => %{"schema" => %{"type" => "string", "format" => "binary"}}
        }
      else
        %{"application/json" => %{"schema" => %{"$ref" => "#/components/schemas/Document"}}}
      end

    body_fields =
      ((Map.get(cmd, "args", []) || []) ++ Enum.reject(flags, &client_consumed_flag?/1))
      |> Enum.reject(fn a -> Map.get(a, "name") in placeholders end)

    %{
      "required" => true,
      "description" => body_description(cmd, body_fields),
      "content" => content
    }
  end

  defp body_description(cmd, body_fields) do
    cond do
      Map.get(cmd, "batch", false) ->
        "An atomic batch of mutations (create/patch/publish/unpublish/delete)."

      body_fields != [] ->
        names = Enum.map_join(body_fields, ", ", &body_field_name/1)
        "Request body fields: #{names}."

      true ->
        "Request body."
    end
  end

  # A repeatable flag is a list on the wire (the CLI's buildBody ships it as a
  # JSON array even at length one), so the description says so.
  defp body_field_name(%{"repeatable" => true} = field), do: "#{field["name"]} (array)"
  defp body_field_name(field), do: Map.get(field, "name")

  # A write command's flags are body fields (task-5a889361f1a2ebd6), except the
  # ones the CLI consumes itself: `file` IS the body (or seeds it), `set` folds
  # arbitrary key=value fields in, and `quiet`/`all` never leave the client.
  # Mirrors the clientConsumed set in commandFlagBelongsInBody
  # (internal/cli/run.go); change the two together.
  @client_consumed_flags ~w(file set quiet all)

  defp client_consumed_flag?(flag) do
    Map.get(flag, "name") in @client_consumed_flags or Map.get(flag, "type") == "file"
  end

  # ── Responses ──────────────────────────────────────────────────────────────

  defp responses_for(%{"id" => "bulldocs.create"} = cmd, _template) do
    %{
      "201" => success_response(cmd),
      "400" =>
        err_resp("Malformed native-block payload, draft namespace or unsupported revision fence.")
    }
    |> maybe_ref(true, ["401", "403", "409", "422"])
    |> Map.put("429", %{"$ref" => "#/components/responses/RateLimited"})
  end

  defp responses_for(%{"id" => "bulldocs.render"} = cmd, _template) do
    %{
      "200" =>
        Map.put(success_response(cmd), "description", "The reader's HTML; nothing stored."),
      "400" => err_resp("The body is not JSON (malformed)."),
      "413" =>
        err_resp(
          "payload_too_large: the body is over 2 MiB. render_too_large: the HTML would pass 16 MiB."
        )
    }
    |> maybe_ref(true, ["401", "403", "422"])
    |> Map.put("429", %{"$ref" => "#/components/responses/RateLimited"})
  end

  defp responses_for(%{"id" => "dataset.delete"} = cmd, template) do
    cmd
    |> default_responses(template)
    |> Map.put("202", %{
      "description" =>
        "Still deleting. Poll with the same DELETE and ?dataset_id=<dataset_id>; it answers this run's receipt once.",
      "content" => %{
        "application/json" => %{
          "schema" => %{
            "type" => "object",
            "required" => ["deleting", "dataset", "dataset_id"],
            "properties" => %{
              "deleting" => %{"type" => "boolean", "enum" => [true]},
              "dataset" => %{"type" => "string"},
              "dataset_id" => %{"type" => "string", "format" => "uuid"}
            }
          }
        }
      }
    })
    |> Map.put(
      "409",
      err_resp(
        "production_dataset_protected, dataset_in_shared_search, dataset_media_referenced, or dataset_recreated: an earlier delete of the name finished (its receipt in details.receipt) and the name holds a new dataset."
      )
    )
    |> Map.put(
      "503",
      err_resp(
        "The delete stopped (timeout, contended, database error or restart) and rolled back, or too many deletes run on the node (dataset_delete_busy, Retry-After); the dataset is whole."
      )
    )
  end

  defp responses_for(%{"id" => "auth.create-token"} = cmd, template) do
    cmd
    |> default_responses(template, "201")
    |> put_in(["201", "description"], "Personal access token created.")
  end

  defp responses_for(%{"id" => "doc.changes"} = cmd, template) do
    cmd
    |> default_responses(template)
    |> Map.put(
      "400",
      err_resp(
        "malformed: ?limit is not a whole number, or ?since is not a cursor this server issued for this dataset at this URL."
      )
    )
  end

  defp responses_for(%{"id" => "schema.recompute"} = cmd, template) do
    cmd
    |> default_responses(template, "202")
    |> Map.drop(["409", "412"])
    |> put_in(
      ["202", "description"],
      "Accepted: the rebuild runs in background pages. Follow jobId with schema hook-runs."
    )
    |> Map.put(
      "422",
      err_resp("validation_failed: no field of the schema declares a derived rule.")
    )
  end

  defp responses_for(%{"id" => "chat.send_message"} = cmd, template) do
    cmd
    |> default_responses(template, "202")
    |> put_in(
      ["202", "description"],
      "Accepted: the turn was sent. id and seq name the user row this request stored."
    )
  end

  defp responses_for(%{"id" => "schema.hook-runs"} = cmd, template) do
    cmd
    |> default_responses(template)
    |> Map.put("422", err_resp("validation_failed: state is not a run state."))
  end

  defp responses_for(cmd, template), do: default_responses(cmd, template)

  # The mutate batch's 5xx may answer a write that COMMITTED; it then says so in
  # a response header (Barkpark.Idempotency), on the first answer and on every
  # replay. Declared here so a client reads it off the spec, not off the
  # Idempotency-Key prose. Only a 5xx carries it: a 4xx is a refusal.
  defp maybe_committed_fault(responses, template) do
    if marks_committed?(template),
      do:
        Map.put(responses, "5XX", %{
          "description" =>
            "Server fault. With `Idempotency-Committed: true` the write committed and " <>
              "only the answer failed: do not retry under a new key.",
          "headers" => %{
            "Idempotency-Committed" => %{
              "description" =>
                "`true` when the batch committed before this fault (sent only with an " <>
                  "Idempotency-Key, and replayed with it). Absent: the fault may or may " <>
                  "not hide a commit.",
              "schema" => %{"type" => "string", "enum" => ["true"]}
            }
          },
          "content" => %{
            "application/json" => %{"schema" => %{"$ref" => "#/components/schemas/Error"}}
          }
        }),
      else: responses
  end

  defp default_responses(cmd, template, status \\ "200") do
    method = cmd |> get_in(["http", "method"]) |> to_string() |> String.upcase()
    tier = Map.get(cmd, "auth_tier", "admin")
    has_path_param? = path_placeholders(template) != []

    base = %{status => success_response(cmd)}

    base
    |> maybe_ref(tier != "none", ["401", "403"])
    |> maybe_ref(has_path_param?, ["404"])
    |> maybe_ref(method in ~w(POST PUT PATCH DELETE), ["409", "412", "422"])
    |> Map.put("429", %{"$ref" => "#/components/responses/RateLimited"})
  end

  # Per-command 200 bodies that are NOT a Document. The default below points every
  # command at `#/components/schemas/Document`, which is right for the data API
  # and wrong for the handful of auth verbs that answer a receipt. pds-w36 c0:
  # POST /v1/auth/reset answers `{ok, sessionsRevoked}` (auth_controller.ex
  # renders the ok flag beside `sessionsRevoked: sessions_revoked`) and the spec
  # promised a Document — so the JS SDK and docs/auth-user-sessions.md carried a
  # field the manifest never declared. Keyed by command id; add a row when a
  # verb answers a receipt shape, never widen the default.
  @receipt_schemas %{
    "chat.send_message" => %{
      "type" => "object",
      "required" => ["accepted"],
      "properties" => %{
        "accepted" => %{"type" => "boolean", "enum" => [true]},
        "id" => %{
          "type" => "integer",
          "description" =>
            "Id of the stored user row. Absent, with seq, when the turn runs but its row could not be stored."
        },
        "seq" => %{
          "type" => "integer",
          "minimum" => 1,
          "description" => "The row's seq in the session, as in the session's messages."
        }
      }
    },
    "doc.changes" => %{
      "type" => "object",
      "required" => ["changes", "count", "limit", "since", "cursor", "has_more"],
      "properties" => %{
        "changes" => %{
          "type" => "array",
          "items" => %{
            "type" => "object",
            "required" => [
              "doc_id",
              "type",
              "project_id",
              "mutation",
              "rev",
              "previous_rev",
              "deleted",
              "cursor",
              "event_id",
              "timestamp"
            ],
            "properties" => %{
              "doc_id" => %{"type" => "string"},
              "type" => %{"type" => "string"},
              "project_id" => %{"type" => ["string", "null"], "format" => "uuid"},
              "mutation" => %{"type" => "string"},
              "rev" => %{"type" => ["string", "null"]},
              "previous_rev" => %{"type" => ["string", "null"]},
              "deleted" => %{"type" => "boolean"},
              "cursor" => %{
                "type" => "string",
                "description" => "Opaque; the position just past this change."
              },
              "event_id" => %{
                "type" => "string",
                "description" => "The event id, as a listen stream's Last-Event-ID."
              },
              "timestamp" => %{"type" => "string", "format" => "date-time"}
            }
          }
        },
        "count" => %{"type" => "integer", "minimum" => 0},
        "limit" => %{"type" => "integer", "minimum" => 1, "maximum" => 200},
        "since" => %{"type" => "string"},
        "cursor" => %{
          "type" => "string",
          "description" =>
            "Opaque position of the last event this page scanned; send it back as ?since=."
        },
        "has_more" => %{"type" => "boolean"}
      },
      "additionalProperties" => false
    },
    "bulldocs.render" => %{
      "type" => "object",
      "required" => ["html"],
      "properties" => %{"html" => %{"type" => "string"}},
      "additionalProperties" => false
    },
    "bulldocs.create" => %{
      "type" => "object",
      "required" => ["ok", "slug", "rev", "title", "liveview_path", "scoped_liveview_path"],
      "properties" => %{
        "ok" => %{"type" => "boolean", "enum" => [true]},
        "slug" => %{"type" => "string"},
        "rev" => %{"type" => "string"},
        "title" => %{"type" => "string"},
        "liveview_path" => %{"type" => "string"},
        "scoped_liveview_path" => %{"type" => ["string", "null"]}
      }
    },
    "dataset.delete" => %{
      "type" => "object",
      "required" => [
        "deleted",
        "dataset",
        "documents",
        "media_files",
        "swept",
        "detached",
        "tokens_revoked"
      ],
      "properties" => %{
        "deleted" => %{"type" => "boolean", "enum" => [true]},
        "dataset" => %{
          "type" => "object",
          "properties" => %{
            "id" => %{"type" => "string"},
            "slug" => %{"type" => "string"},
            "name" => %{"type" => "string"}
          }
        },
        "documents" => %{"type" => "integer", "minimum" => 0},
        "media_files" => %{"type" => "integer", "minimum" => 0},
        "swept" => %{"type" => "object", "additionalProperties" => %{"type" => "integer"}},
        "detached" => %{"type" => "object", "additionalProperties" => %{"type" => "integer"}},
        "tokens_revoked" => %{"type" => "integer", "minimum" => 0}
      }
    },
    "schema.recompute" => %{
      "type" => "object",
      "required" => ["type", "dataset", "jobId", "documents"],
      "properties" => %{
        "type" => %{"type" => "string"},
        "dataset" => %{"type" => "string"},
        "jobId" => %{"type" => "integer", "description" => "The first run; see schema hook-runs."},
        "documents" => %{
          "type" => "integer",
          "minimum" => 0,
          "description" => "Published documents of the type the rebuild will visit."
        }
      },
      "additionalProperties" => false
    },
    "schema.hook-runs" => %{
      "type" => "object",
      "required" => ["type", "dataset", "count", "runs"],
      "properties" => %{
        "type" => %{"type" => "string"},
        "dataset" => %{"type" => "string"},
        "count" => %{"type" => "integer", "minimum" => 0},
        "runs" => %{
          "type" => "array",
          "items" => %{
            "type" => "object",
            "required" => ["id", "mode", "type", "state", "failed", "attempt", "errors"],
            "properties" => %{
              "id" => %{"type" => "integer"},
              "mode" => %{"type" => "string", "enum" => ["doc", "type"]},
              "type" => %{"type" => "string"},
              "docId" => %{"type" => ["string", "null"]},
              "trigger" => %{"type" => ["string", "null"]},
              "sourceId" => %{"type" => ["string", "null"]},
              "depth" => %{"type" => ["integer", "null"]},
              "state" => %{
                "type" => "string",
                "enum" =>
                  ~w(available scheduled executing retryable completed discarded cancelled)
              },
              "failed" => %{"type" => "boolean"},
              "attempt" => %{"type" => "integer", "minimum" => 0},
              "maxAttempts" => %{"type" => "integer", "minimum" => 1},
              "errors" => %{
                "type" => "array",
                "items" => %{
                  "type" => "object",
                  "properties" => %{
                    "attempt" => %{"type" => "integer"},
                    "at" => %{"type" => "string"},
                    "error" => %{"type" => "string"}
                  }
                }
              },
              "insertedAt" => %{"type" => ["string", "null"], "format" => "date-time"},
              "scheduledAt" => %{"type" => ["string", "null"], "format" => "date-time"},
              "attemptedAt" => %{"type" => ["string", "null"], "format" => "date-time"},
              "completedAt" => %{"type" => ["string", "null"], "format" => "date-time"},
              "discardedAt" => %{"type" => ["string", "null"], "format" => "date-time"},
              "cancelledAt" => %{"type" => ["string", "null"], "format" => "date-time"}
            }
          }
        }
      },
      "additionalProperties" => false
    },
    "auth.reset" => %{
      "type" => "object",
      "required" => ["ok", "sessionsRevoked"],
      "properties" => %{
        "ok" => %{"type" => "boolean", "enum" => [true]},
        "sessionsRevoked" => %{
          "type" => "integer",
          "minimum" => 0,
          "description" =>
            "Count of the user's OTHER sessions revoked by this reset (the current one stays live)."
        }
      },
      "additionalProperties" => false
    }
  }

  defp success_response(cmd) do
    schema =
      case Map.fetch(@receipt_schemas, Map.get(cmd, "id")) do
        {:ok, receipt} -> receipt
        :error -> %{"$ref" => "#/components/schemas/Document"}
      end

    %{
      "description" =>
        if(Map.get(cmd, "writes", false), do: "Mutation applied.", else: "Success."),
      "content" => %{"application/json" => %{"schema" => schema}}
    }
  end

  @status_to_response %{
    "401" => "Unauthorized",
    "403" => "Forbidden",
    "404" => "NotFound",
    "409" => "Conflict",
    "412" => "PreconditionFailed",
    "422" => "ValidationFailed"
  }

  defp maybe_ref(responses, false, _statuses), do: responses

  defp maybe_ref(responses, true, statuses) do
    Enum.reduce(statuses, responses, fn status, acc ->
      name = Map.fetch!(@status_to_response, status)
      Map.put(acc, status, %{"$ref" => "#/components/responses/#{name}"})
    end)
  end

  # ── Security ───────────────────────────────────────────────────────────────

  # `none` → public (empty security); every higher tier requires the bearer
  # token. The scoped tiers and `ingest` also require a token — never anon.
  defp security_for("none"), do: []
  defp security_for(_tier), do: [%{"bearerAuth" => []}]

  defp security_schemes do
    %{
      "bearerAuth" => %{
        "type" => "http",
        "scheme" => "bearer",
        "description" =>
          "An API token minted via `bp token` / the Studio. The minimum " <>
            "permission tier per operation is annotated as `x-barkpark-scope`."
      }
    }
  end

  # ── Shared components — lift the §9 error table into the spec ───────────────

  defp shared_schemas do
    %{
      "Error" => %{
        "type" => "object",
        "required" => ["error"],
        "description" =>
          "The canonical v1 error envelope (docs/api-v1.md §9). `code` is the " <>
            "stable machine key; `request_id` mirrors the `x-request-id` header.",
        "properties" => %{
          "error" => %{
            "type" => "object",
            "required" => ["code", "message"],
            "properties" => %{
              "code" => %{"type" => "string", "enum" => error_code_enum()},
              "message" => %{"type" => "string"},
              "request_id" => %{
                "type" => "string",
                "description" => "Mirrors the `x-request-id` response header."
              },
              "hint" => %{
                "type" => "string",
                "description" => "An imperative one-line fix suggestion, when available."
              },
              "details" => %{"type" => "object", "additionalProperties" => true},
              "findings" => %{
                "type" => "array",
                "description" =>
                  "Structured form of `details`, on content-schema `validation_failed` " <>
                    "responses, for a refused save and a refused publish: one entry per " <>
                    "finding, with the text under `details` as its `message`, plus a " <>
                    "stable `code` and a `params` map (task-1dac662bed153203). For a " <>
                    "cross-field rule, a slug in use and a refused link address, " <>
                    "`details` may put the path and a colon in front of that text. A " <>
                    "refused publish, a direct publish included, leaves out a finding at " <>
                    "a field the caller may not read. Additive — a client reading only " <>
                    "`details` is unaffected.",
                "items" => %{
                  "type" => "object",
                  "required" => ["path", "message", "code"],
                  "properties" => %{
                    "path" => %{"type" => "string"},
                    "message" => %{"type" => "string"},
                    "code" => %{"type" => "string"},
                    "params" => %{"type" => "object", "additionalProperties" => true}
                  }
                }
              }
            }
          }
        }
      },
      # A deliberately open document envelope. v1 of this slug ships
      # operation-level schemas; per-type bodies (schema-v2 field defs) are a
      # follow-up — see the module doc / design §A.3.
      "Document" => %{
        "type" => "object",
        "description" =>
          "A Barkpark document. `_id`/`_type`/`_rev` are always present; the " <>
            "remaining fields are schema-defined (see GET /v1/schemas/:dataset).",
        "additionalProperties" => true,
        "properties" => %{
          "_id" => %{"type" => "string"},
          "_type" => %{"type" => "string"},
          "_rev" => %{"type" => "string"}
        }
      }
    }
  end

  @doc """
  The `Error.code` enum, sourced from the live `Content.Errors` code table so
  the spec and the runtime can never silently diverge.
  """
  @spec error_code_enum() :: [String.t()]
  def error_code_enum do
    Errors.known_codes() |> Enum.sort()
  end

  defp shared_error_responses do
    %{
      "Unauthorized" => err_resp("Missing or invalid token."),
      "Forbidden" => err_resp("Token lacks the required permission."),
      "NotFound" => err_resp("Resource not found in this scope."),
      "Conflict" => err_resp("Document already exists."),
      "PreconditionFailed" => err_resp("`ifRevisionID` did not match the current `_rev`."),
      "ValidationFailed" => err_resp("Document failed schema validation."),
      "RateLimited" => err_resp("Rate limit exceeded.", retry_after: true)
    }
  end

  defp err_resp(description, opts \\ []) do
    base = %{
      "description" => description,
      "content" => %{
        "application/json" => %{"schema" => %{"$ref" => "#/components/schemas/Error"}}
      }
    }

    if Keyword.get(opts, :retry_after, false) do
      Map.put(base, "headers", %{
        "Retry-After" => %{
          "description" => "Seconds to wait before retrying.",
          "schema" => %{"type" => "integer"}
        }
      })
    else
      base
    end
  end

  # ── Type mapping ───────────────────────────────────────────────────────────

  defp json_type("int"), do: "integer"
  defp json_type("bool"), do: "boolean"
  defp json_type("file"), do: "string"
  defp json_type(_), do: "string"
end
