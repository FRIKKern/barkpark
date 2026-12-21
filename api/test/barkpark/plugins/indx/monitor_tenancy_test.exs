defmodule Barkpark.Plugins.Indx.MonitorTenancyTest do
  @moduledoc """
  Indx outcome counters are keyed by the TENANT-PARTITIONED index key
  (`Indexer.index_key/2`), not the bare dataset string. Two workspaces that
  both own a dataset called `production` search two different physical
  indexes, so one tenant's failures must not read as the other's, and an
  operator reading one tenant's counters must not see another tenant's
  last error.
  """
  use Barkpark.DataCase, async: false

  # Plugins-off: Indx's Monitor runs under the Indx plugin's supervisor, which is off.
  @moduletag :requires_plugins

  alias Barkpark.Plugins.Indx.{Indexer, Monitor, Retriever}

  @pointer_term {Barkpark.Plugins.Indx.Indexer, :live_dataset}

  # Injected via `opts[:client]`: the engine is down for every call.
  defmodule DownClient do
    def search_full(_dataset, _text, _opts), do: {:error, :econnrefused}
  end

  setup do
    Monitor.reset()

    dataset = "indxmon#{System.unique_integer([:positive])}"
    ws_a = Ecto.UUID.generate()
    ws_b = Ecto.UUID.generate()
    key_a = Indexer.index_key(dataset, workspace_id: ws_a)
    key_b = Indexer.index_key(dataset, workspace_id: ws_b)

    # Seat a live dataset for BOTH tenants' keys, or `search/4` short-circuits
    # before the client is called and nothing is recorded.
    prior = :persistent_term.get(@pointer_term, %{})

    table =
      prior
      |> Map.put(key_a, %{dataset: "idx-a-#{dataset}"})
      |> Map.put(key_b, %{dataset: "idx-b-#{dataset}"})

    :persistent_term.put(@pointer_term, table)
    on_exit(fn -> :persistent_term.put(@pointer_term, prior) end)

    %{dataset: dataset, ws_a: ws_a, ws_b: ws_b, key_a: key_a, key_b: key_b}
  end

  test "a workspace's fallback counts under its own index key only", ctx do
    opts = [workspace_id: ctx.ws_a, client: DownClient]
    assert {[], 0, %{}} = Retriever.search(ctx.dataset, %{terms: ["x"]}, %{}, opts)

    a = Monitor.snapshot(ctx.key_a)
    assert a.fallback == 1
    assert a.last_error_reason =~ "econnrefused"

    # The co-tenant sharing the dataset NAME sees nothing of it.
    b = Monitor.snapshot(ctx.key_b)
    assert b.fallback == 0
    assert b.last_error_reason == nil

    # Both tenants write: each count stays with its own key.
    opts_b = [workspace_id: ctx.ws_b, client: DownClient]
    for _ <- 1..2, do: Retriever.search(ctx.dataset, %{terms: ["x"]}, %{}, opts_b)
    assert Monitor.snapshot(ctx.key_a).fallback == 1
    assert Monitor.snapshot(ctx.key_b).fallback == 2

    # And nothing is pooled under the bare dataset string any more.
    assert Monitor.snapshot(ctx.dataset).total == 0
  end
end
