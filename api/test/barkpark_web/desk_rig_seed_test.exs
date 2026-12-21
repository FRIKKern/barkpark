defmodule BarkparkWeb.DeskRigSeedTest do
  @moduledoc """
  `scripts/desk-rig-local/seed.exs` mints the rig's admin token for RIG_DATASET
  (#33673, task-af322e8cd787690f). The rig's `node run.mjs reset` writes schemas
  and data under `/w/<ws>/p/<project>/v1/.../<RIG_DATASET>` with that token; a
  dataset other than the default must answer 2xx, not 401.

  The seed is run as the rig runs it (the script file itself), in the test's
  sandbox, then the token is used on the routes reset calls.
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.RateLimiterSandbox

  alias Barkpark.Auth
  alias Barkpark.Auth.ApiToken
  alias Barkpark.Repo

  @seed Path.expand("../../../scripts/desk-rig-local/seed.exs", __DIR__)

  setup :reset_rate_limiter!

  setup do
    prev = for k <- ~w(RIG_TOKEN RIG_DATASET), into: %{}, do: {k, System.get_env(k)}

    on_exit(fn ->
      for {k, v} <- prev, do: if(v, do: System.put_env(k, v), else: System.delete_env(k))
    end)

    %{raw: "bpdeskrig_test_#{System.unique_integer([:positive])}"}
  end

  defp seed!(raw, dataset) do
    System.put_env("RIG_TOKEN", raw)
    System.put_env("RIG_DATASET", dataset)

    out = ExUnit.CaptureIO.capture_io(fn -> Code.eval_file(@seed) end)
    [_, ws, project] = Regex.run(~r/^RIG_SCOPE (\S+) (\S+)$/m, out)
    refute out =~ raw
    {ws, project}
  end

  defp as(raw) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> raw)
    |> put_req_header("content-type", "application/json")
  end

  # What `node run.mjs reset` (barkpark-studio scripts/seed-barkpark.mjs) does first:
  # a schema, a mutate, a query, all on the scoped routes and RIG_DATASET.
  defp reset_calls(raw, {ws, project}, dataset) do
    base = "/w/#{ws}/p/#{project}/v1"
    schema = %{"name" => "rigpost", "title" => "Rig post", "fields" => []}

    mutate = %{
      "mutations" => [%{"createOrReplace" => %{"_id" => "rig-1", "_type" => "rigpost"}}]
    }

    [
      as(raw) |> post("#{base}/schemas/#{dataset}", Jason.encode!(schema)),
      as(raw) |> post("#{base}/data/mutate/#{dataset}", Jason.encode!(mutate)),
      as(raw) |> get("#{base}/data/query/#{dataset}/rigpost?perspective=raw&limit=1000"),
      as(raw) |> get("#{base}/schemas/#{dataset}/rigpost"),
      as(raw) |> get("#{base}/media/#{dataset}?limit=200&offset=0")
    ]
    |> Enum.map(& &1.status)
  end

  defp passed?(statuses), do: Enum.all?(statuses, &(&1 in 200..201))

  defp token(raw), do: Repo.get_by!(ApiToken, token_hash: ApiToken.hash_token(raw))

  test "a RIG_DATASET other than the default: the seed token passes reset's calls",
       %{raw: raw} do
    scope = seed!(raw, "e2e-x-desk")

    statuses = reset_calls(raw, scope, "e2e-x-desk")
    assert passed?(statuses), inspect(statuses)

    assert %ApiToken{dataset: "e2e-x-desk", dataset_bound: true} = token(raw)

    # Bound: the rig's token reaches its own dataset and gets 403 on all five
    # reset routes against production.
    assert reset_calls(raw, scope, "production") == [403, 403, 403, 403, 403]
  end

  test "a token the seed finds bound to another dataset is replaced, never reused",
       %{raw: raw} do
    {ws, _} = Barkpark.TenancyFixtures.ensure_default_scope!()

    {:ok, old} =
      Auth.create_token(raw, "desk-rig-local", "production", ["admin"], ws.id,
        dataset_bound: true
      )

    assert %ApiToken{dataset: "production", dataset_bound: true} = token(raw)

    scope = seed!(raw, "e2e-x-desk")

    refute Repo.get(ApiToken, old.id)
    assert %ApiToken{dataset: "e2e-x-desk", dataset_bound: true} = new = token(raw)
    refute new.id == old.id

    statuses = reset_calls(raw, scope, "e2e-x-desk")
    assert passed?(statuses), inspect(statuses)
  end

  test "a rerun on the same dataset keeps the token", %{raw: raw} do
    seed!(raw, "e2e-x-desk")
    first = token(raw)
    seed!(raw, "e2e-x-desk")
    assert token(raw).id == first.id
    refute Repo.get!(ApiToken, first.id).revoked_at
  end
end
