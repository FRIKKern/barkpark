defmodule BarkparkWeb.MetaController do
  @moduledoc """
  Handshake endpoint for SDK clients. No auth, rate-limit exempt.

  Returns API version window, server time, and schema hash(es) so clients
  can detect schema drift without reading every schema.

  ## Credentials are never read

  The route rides `:api_unlimited`, which resolves no token, so every caller
  is answered the same way, with or without an `Authorization` header:

    * no `?dataset=` → `currentDatasetSchemaHash` is `%{}`. The route lists no
      dataset names; a caller that needs its datasets lists them with a
      bearer at `GET /api/workspaces/:workspace_slug/projects/:project_slug/datasets`.
    * `?dataset=<name>` → that dataset's 16-hex hash (Default-confined). The
      JS SDK's `handshake()` always sends `?dataset=`; the CLI (`whoami`,
      `connect`) reads only the time, version window and `production`.

  `BarkparkWeb.FreshBoxReadsTest` pins both arms for an anonymous and an
  authenticated caller.
  """

  use BarkparkWeb, :controller

  alias Barkpark.Content

  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]

  @min_api_version "2026-04-01"
  @max_api_version "2026-04-17"

  # Server-authoritative production signal for the CLI's destructive-write
  # guard (onb-backlog-isprod-custom-host-write-confirm): the client's
  # isProd/isProdServer heuristics fail CLOSED on any non-local host, and
  # `production: false` here is the one server-side signal that lets a genuine
  # non-prod instance (LAN dev box, staging on a dev build) skip the confirm.
  # Compile-time on purpose — only the deployment knows its role, and a prod
  # build can never talk itself out of the guard at runtime. Rides /v1/meta
  # (tolerant plain-map JSON both directions) and must NEVER move into the
  # capabilities manifest: CLI manifest decoding is strict
  # (DisallowUnknownFields), so an unknown manifest key bricks older CLIs.
  @production Mix.env() == :prod

  def index(conn, params) do
    hash =
      case Map.get(params, "dataset") do
        ds when is_binary(ds) -> Content.schema_hash_for_dataset(ds, scope_opts(conn))
        _ -> anonymous_dataset_hashes()
      end

    json(conn, %{
      minApiVersion: @min_api_version,
      maxApiVersion: @max_api_version,
      serverTime: DateTime.utc_now() |> DateTime.to_iso8601(),
      currentDatasetSchemaHash: hash,
      production: @production
    })
  end

  # NO DATASET NAMES WITHOUT A NAME IN HAND. This route has no credential, so
  # its all-datasets arm answers an empty map: a caller learns a dataset's hash
  # only by naming the dataset (`?dataset=`, Default-confined through
  # `scope_to_dataset`). The key stays, so the handshake keeps its shape.
  defp anonymous_dataset_hashes, do: %{}
end
