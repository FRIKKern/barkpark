defmodule Barkpark.Plugins.Barkifact.SweepRaceTest do
  @moduledoc """
  #36382 item 1: an applied orphan sweep that runs while a publish is in
  flight (its blob written, its rows not yet committed) keeps that blob.

  The publish is held between its blob write and its commit by a lock on its
  dataset row, which its document insert waits for. No SQL sandbox: the
  publish, the lock holder and the sweep are separate Postgres sessions.
  """
  use ExUnit.Case, async: false

  # Plugins-off: publishes through Barkifact's routes.
  @moduletag :requires_plugins

  import Phoenix.ConnTest
  import Plug.Conn

  alias Barkpark.{Auth, Repo, Tenancy}
  alias Barkpark.Plugins.Barkifact.Sweep
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias Ecto.Adapters.SQL.Sandbox

  @endpoint BarkparkWeb.Endpoint
  @png <<137, 80, 78, 71, 0, 255>>

  setup do
    :ok = Sandbox.checkout(Repo, sandbox: false)

    dir = Path.join(System.tmp_dir!(), "barkifact-sweep-race-" <> Ecto.UUID.generate())
    prior = Application.get_env(:barkpark, :media_upload_dir)
    Application.put_env(:barkpark, :media_upload_dir, dir)

    tag = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "bksweep-#{tag}", name: "bksweep #{tag}"})
    {:ok, project} = Tenancy.create_project(ws, %{slug: "bksweep-p-#{tag}", name: "p"})
    {:ok, dataset} = Tenancy.create_dataset(project, %{slug: "pages", name: "Pages"})

    {:ok, _} =
      Tenancy.set_workspace_plugin_settings(ws.id, %{"barkifact" => %{"enabled" => true}})

    raw = "barkifact-sweep-race-" <> Ecto.UUID.generate()
    {:ok, token} = Auth.create_token(raw, "race", "pages", ["read", "write", "admin"], nil)
    {:ok, _} = TenancyAuth.create_membership(ws.id, token.id, "owner", "api_token")

    on_exit(fn ->
      Application.put_env(:barkpark, :media_upload_dir, prior)
      File.rm_rf(dir)
      :ok = Sandbox.checkout(Repo, sandbox: false)
      Repo.query!("DELETE FROM workspaces WHERE id = $1::text::uuid", [ws.id])
      Repo.query!("DELETE FROM api_tokens WHERE id = $1::text::uuid", [token.id])
    end)

    %{
      dataset: dataset,
      dir: dir,
      token: raw,
      root: "/w/#{ws.slug}/p/#{project.slug}/v1/barkifacts"
    }
  end

  test "an applied sweep keeps the blob of a publish that has not committed yet", ctx do
    parent = self()

    holder =
      Task.async(fn ->
        :ok = Sandbox.checkout(Repo, sandbox: false)

        Repo.transaction(fn ->
          Repo.query!("SELECT 1 FROM datasets WHERE id = $1 FOR UPDATE", [
            Ecto.UUID.dump!(ctx.dataset.id)
          ])

          send(parent, :held)

          receive do
            :release -> :ok
          after
            15_000 -> :ok
          end
        end)
      end)

    assert_receive :held, 5_000

    publisher =
      Task.async(fn ->
        :ok = Sandbox.checkout(Repo, sandbox: false)
        publish(ctx)
      end)

    # The blob is written before the publish's transaction; wait until it is.
    assert wait_until(fn -> blobs(ctx) != [] end)
    [in_flight] = blobs(ctx)
    assert Task.yield(publisher, 200) == nil

    assert {:ok, report} = Sweep.run(apply: true)
    assert report.deleted == 0
    assert in_flight in blobs(ctx)

    send(holder.pid, :release)
    Task.await(holder, 15_000)
    assert %{"id" => id} = Task.await(publisher, 15_000) |> json_response(201)

    # The publish committed and its file reads back the bytes it sent.
    file = read(ctx, id, "dot.png")
    assert file["base64"] == Base.encode64(@png)

    # And with its rows committed, even an old copy of the blob is kept.
    File.touch!(Path.join(ctx.dir, in_flight), 0)
    assert {:ok, %{orphans: 0}} = Sweep.run(apply: true)
    assert blobs(ctx) == [in_flight]
  end

  defp publish(ctx) do
    body = %{
      "entry" => "<title>Race</title>",
      "files" => [
        %{
          "path" => "dot.png",
          "contentType" => "image/png",
          "size" => byte_size(@png),
          "base64" => Base.encode64(@png)
        }
      ]
    }

    conn(ctx.token)
    |> put_req_header("content-type", "application/json")
    |> dispatch(@endpoint, :post, ctx.root <> "?dataset=pages", Jason.encode!(body))
  end

  defp read(ctx, id, path) do
    query = URI.encode_query(%{"path" => path, "dataset" => "pages"})

    conn(ctx.token)
    |> dispatch(@endpoint, :get, ctx.root <> "/" <> id <> "?" <> query)
    |> json_response(200)
  end

  defp conn(token) do
    BarkparkWeb.ConnCase.scoped_conn()
    |> put_req_header("accept", "application/json")
    |> put_req_header("authorization", "Bearer " <> token)
  end

  defp wait_until(fun, tries \\ 100) do
    cond do
      fun.() -> true
      tries == 0 -> false
      true -> Process.sleep(20) && wait_until(fun, tries - 1)
    end
  end

  defp blobs(ctx) do
    Path.wildcard(Path.join([ctx.dir, "barkifact", "**"]))
    |> Enum.filter(&File.regular?/1)
    |> Enum.map(&Path.relative_to(&1, ctx.dir))
  end
end
