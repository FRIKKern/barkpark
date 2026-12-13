defmodule Barkpark.Plugins.Indx do
  @moduledoc """
  The Indx search engine as a plugin (manifest `priv/plugins/indx/plugin.json`).

  Core reaches Indx only through what this module declares:

    * `register_workers/1` — `Barkpark.Plugins.Indx.Supervisor` (Auth, Monitor,
      Recovery). The plugin tier starts before Oban, so the `:indx` queue's
      jobs still find `Auth.token/0` up.
    * `oban_queues/0` — the `indx` queue `IndexerWorker` runs on.
    * `search_retrievers/0` — the `"indx"` engine for
      `Barkpark.Search.Retrievers`. With the plugin off the engine is unknown,
      and an unknown engine falls back to Postgres.

  `BARKPARK_PLUGINS` lists keep Indx on without naming it
  (`Barkpark.Plugins.EnvConfig`), as they did when Indx was wired into core.
  Only the kill switch (`BARKPARK_PLUGINS=`) turns it off.

  It declares no `lifecycle_hooks/0`: before it had a manifest nothing
  registered `Barkpark.Plugins.Indx.Lifecycle`, and turning those hooks on is
  a change of its own.
  """

  use Barkpark.Plugin, manifest_path: "../../../priv/plugins/indx/plugin.json"

  @impl Barkpark.Plugin
  def register_workers(_ctx), do: [Barkpark.Plugins.Indx.Supervisor]

  @doc "Concurrency 2: rebuilds are debounced and unique per scope."
  @impl Barkpark.Plugin
  def oban_queues, do: [indx: 2]

  @impl Barkpark.Plugin
  def search_retrievers, do: %{"indx" => Barkpark.Plugins.Indx.Retriever}
end
