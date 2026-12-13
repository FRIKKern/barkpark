defmodule Barkpark.Plugins.Barkifact.TeardownRaceTest do
  @moduledoc """
  #36389 item 3: a Barkifact published while its workspace or dataset is torn
  down must not leave blobs behind.

  The teardown reads revisions in the `:before_delete_scope` hook, where
  Barkifact queues its purge jobs, and only later lets the scope row's delete
  cascade. A publish that committed in between was removed by the cascade
  with no hook, so its blob stayed on disk with no row and no job naming it.

  These tests hold the teardown right after Barkifact's hook ran (the hook
  dispatcher's telemetry event runs on the teardown's own stack), publish from
  a second real transaction, and then let the teardown finish. No SQL
  sandbox: the race is between two Postgres sessions.
  """
  use ExUnit.Case, async: false

  # Plugins-off: publishes through Barkifact's routes and relies on its teardown hook.
  @moduletag :requires_plugins

  import Phoenix.ConnTest
  import Plug.Conn

  alias Barkpark.{Auth, Repo, Tenancy}
  alias Barkpark.Plugins.Barkifact.PurgeJob
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias Ecto.Adapters.SQL.Sandbox

  @endpoint BarkparkWeb.Endpoint
  @handler "barkifact-teardown-race"

  setup do
    :ok = Sandbox.checkout(Repo, sandbox: false)

    dir = Path.join(System.tmp_dir!(), "barkifact-race-" <> Ecto.UUID.generate())
    prior = Application.get_env(:barkpark, :media_upload_dir)
    Application.put_env(:barkpark, :media_upload_dir, dir)

    tag = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "bkrace-#{tag}", name: "bkrace #{tag}"})
    {:ok, project} = Tenancy.create_project(ws, %{slug: "bkrace-p-#{tag}", name: "p"})
    {:ok, dataset} = Tenancy.create_dataset(project, %{slug: "pages", name: "Pages"})

    {:ok, _} =
      Tenancy.set_workspace_plugin_settings(ws.id, %{"barkifact" => %{"enabled" => true}})

    raw = "barkifact-race-" <> Ecto.UUID.generate()
    {:ok, token} = Auth.create_token(raw, "race", "pages", ["read", "write", "admin"], nil)
    {:ok, _} = TenancyAuth.create_membership(ws.id, token.id, "owner", "api_token")

    on_exit(fn ->
      :telemetry.detach(@handler)
      Application.put_env(:barkpark, :media_upload_dir, prior)
      File.rm_rf(dir)
      :ok = Sandbox.checkout(Repo, sandbox: false)

      Repo.query!("DELETE FROM oban_jobs WHERE worker = $1 AND args->>'dataset_id' = $2", [
        inspect(PurgeJob),
        dataset.id
      ])

      Repo.query!("DELETE FROM workspaces WHERE id = $1::text::uuid", [ws.id])
      Repo.query!("DELETE FROM api_tokens WHERE id = $1::text::uuid", [token.id])
    end)

    %{
      ws: ws,
      dataset: dataset,
      dir: dir,
      token: raw,
      root: "/w/#{ws.slug}/p/#{project.slug}/v1/barkifacts?dataset=pages"
    }
  end

  test "a publish racing workspace teardown leaves no blob behind", ctx do
    race(ctx, fn -> Tenancy.delete_workspace(ctx.ws) end)
  end

  test "a publish racing dataset teardown leaves no blob behind", ctx do
    race(ctx, fn -> Tenancy.DatasetDelete.delete(ctx.dataset) end)
  end

  defp race(ctx, teardown) do
    parent = self()

    :telemetry.attach(
      @handler,
      [:barkpark, :hooks, :hook, :stop],
      fn _event, _measure, meta, _config ->
        # Only Barkifact's own hook, and only on the teardown's stack.
        if meta.event == :before_delete_scope and meta.module == PurgeJob and
             Process.get(:race_teardown) do
          send(parent, {:hook_ran, self()})

          receive do
            :go -> :ok
          after
            10_000 -> :ok
          end
        end
      end,
      nil
    )

    teardown_task =
      Task.async(fn ->
        :ok = Sandbox.checkout(Repo, sandbox: false)
        Process.put(:race_teardown, true)
        teardown.()
      end)

    assert_receive {:hook_ran, teardown_pid}, 10_000

    publish_task =
      Task.async(fn ->
        :ok = Sandbox.checkout(Repo, sandbox: false)
        publish(ctx)
      end)

    # On main the publish commits at once. Once the teardown holds the scope
    # row, the publish waits for it instead.
    published_early = Task.yield(publish_task, 1_000)
    send(teardown_pid, :go)

    assert {:ok, _} = Task.await(teardown_task, 15_000)
    publish_status = published_early || Task.yield(publish_task, 15_000)
    assert {:ok, status} = publish_status

    run_purge_jobs(ctx.dataset.id)
    assert blobs(ctx) == []
    # The publish waited for the teardown and was refused, as a client
    # error: its scope is gone. A 201 means it committed inside the window.
    assert status in 400..499
  end

  defp publish(ctx) do
    body = %{
      "entry" => "<title>Race</title>",
      "files" => [
        %{
          "path" => "dot.png",
          "contentType" => "image/png",
          "size" => 6,
          "base64" => Base.encode64(<<137, 80, 78, 71, 0, 255>>)
        }
      ]
    }

    BarkparkWeb.ConnCase.scoped_conn()
    |> put_req_header("accept", "application/json")
    |> put_req_header("authorization", "Bearer " <> ctx.token)
    |> put_req_header("content-type", "application/json")
    |> dispatch(@endpoint, :post, ctx.root, Jason.encode!(body))
    |> Map.fetch!(:status)
  end

  # What the queued jobs remove; a blob no job names is the leak.
  defp run_purge_jobs(dataset_id) do
    %{rows: rows} =
      Repo.query!(
        "SELECT args FROM oban_jobs WHERE worker = $1 AND args->>'dataset_id' = $2",
        [inspect(PurgeJob), dataset_id]
      )

    for [args] <- rows, do: :ok = PurgeJob.perform(%Oban.Job{args: args})
  end

  defp blobs(ctx) do
    Path.wildcard(Path.join([ctx.dir, "barkifact", "**"]))
    |> Enum.filter(&File.regular?/1)
  end
end
