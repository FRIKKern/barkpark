defmodule Barkpark.Search.Retriever do
  @moduledoc """
  The public, engine-neutral retriever contract for the document search SEAM.

  A retriever takes a resolved tenant `scope`, a `parsed` query map, the
  surface `config` (string-keyed), and read `opts`, and returns the matching
  hits plus a total count. The built-in `Barkpark.Search.DocumentsRetriever`
  implements this over Postgres and is the default for every surface.

  Plugins back a surface with a different engine by implementing this behaviour
  and declaring the module under an engine name in their
  `Barkpark.Plugin.search_retrievers/0` (or, for an operator, in
  `config :barkpark, :search_retrievers, %{"indx" => MyApp.IndxRetriever}`).

  A surface then opts in by setting its `engine` field (see
  `Barkpark.Search.SurfaceConfigs`) to that name. `Barkpark.Search.Retrievers`
  resolves the engine to the module; an unknown engine falls back to the
  Postgres default, so a misconfiguration never takes a surface dark.

  Tenant scope is threaded through `opts` (`:workspace_id` / `:project_id`);
  every implementer MUST forward those opts into the authoritative Postgres
  read so the seam cannot bypass `Barkpark.Content.Scope.scope_to_workspace_or_global/3`.
  """

  @doc """
  Run a search for the given scope/query/config and return `{hits, total, meta}`;
  `meta` is engine diagnostics and defaults to `%{}`.
  """
  @callback search(
              scope :: String.t(),
              parsed :: map(),
              config :: map(),
              opts :: keyword()
            ) :: {list(), non_neg_integer(), map()}
  @doc "Whether this engine has an index ready for the scope."
  @callback ready?(String.t(), keyword()) :: boolean()

  @doc "Queue a rebuild of this engine's index for the scope."
  @callback reindex(scope :: String.t(), opts :: keyword()) :: {:ok, term()} | {:error, term()}
  @optional_callbacks ready?: 2, reindex: 2
end
