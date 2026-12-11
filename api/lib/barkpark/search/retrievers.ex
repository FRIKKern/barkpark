defmodule Barkpark.Search.Retrievers do
  @moduledoc """
  Engine → retriever-module registry for the document search SEAM.

  The built-in registry maps `"postgres"` to `Barkpark.Search.DocumentsRetriever`.
  Plugins extend it through `Barkpark.Plugin.search_retrievers/0`, which the
  host installs at boot; an operator can also set

      config :barkpark, :search_retrievers, %{"indx" => MyApp.IndxRetriever}

  Registered engines are merged OVER the built-ins, so a plugin could even
  override `"postgres"` if it ever needed to. `resolve/1` reads the surface
  config's `"engine"` (defaulting to `"postgres"`) and returns the module that
  implements `Barkpark.Search.Retriever`. An unknown engine falls back to the
  Postgres default — a misconfigured `engine` never takes a surface dark.
  """

  alias Barkpark.Search.DocumentsRetriever

  @default_engine "postgres"

  @builtin %{@default_engine => DocumentsRetriever}

  @doc """
  Resolve the retriever module for a surface config's engine.

  Reads `config["engine"]` (defaulting to `"postgres"`) and returns the
  registered module, falling back to the Postgres `DocumentsRetriever` for any
  engine that has no registration.
  """
  @spec resolve(map()) :: module()
  def resolve(config) when is_map(config) do
    engine = Map.get(config, "engine") || @default_engine
    Map.get(registry(), engine, DocumentsRetriever)
  end

  @doc "Resolve a retriever that is ready to serve the given scope."
  @spec resolve(map(), String.t(), keyword()) :: module()
  def resolve(config, scope, opts) do
    retriever = resolve(config)

    if Code.ensure_loaded?(retriever) and function_exported?(retriever, :ready?, 2) and
         not retriever.ready?(scope, opts),
       do: DocumentsRetriever,
       else: retriever
  end

  @doc """
  Queue an index rebuild on the engine's retriever (its `reindex/2`).
  `{:error, :not_found}` when no retriever serves the engine or it does not
  rebuild, e.g. with the plugin that serves it off.
  """
  @spec reindex(String.t(), String.t(), keyword()) :: {:ok, term()} | {:error, term()}
  def reindex(engine, scope, opts) when is_binary(engine) and is_binary(scope) do
    with {:ok, retriever} <- Map.fetch(registry(), engine),
         true <- Code.ensure_loaded?(retriever) and function_exported?(retriever, :reindex, 2) do
      retriever.reindex(scope, opts)
    else
      _ -> {:error, :not_found}
    end
  end

  @doc """
  The full engine → module registry (built-ins merged with the engines plugins
  declare, installed at boot into `config :barkpark, :search_retrievers`).
  """
  @spec registry() :: %{optional(String.t()) => module()}
  def registry do
    Map.merge(@builtin, Application.get_env(:barkpark, :search_retrievers, %{}))
  end
end
