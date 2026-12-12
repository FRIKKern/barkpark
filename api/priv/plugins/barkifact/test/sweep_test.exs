defmodule Barkpark.Plugins.Barkifact.SweepTest do
  @moduledoc """
  #36382 item 1: the orphan sweep removes Barkifact blobs no row names, and
  only those, and only when asked to.
  """
  use BarkparkWeb.ConnCase, async: false

  # Plugins-off: publishes through Barkifact's routes.
  @moduletag :requires_plugins

  import ExUnit.CaptureIO

  alias Barkpark.{Auth, Release, Tenancy}
  alias Barkpark.Plugins.Barkifact.Sweep
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  import Barkpark.TenancyFixtures, only: [create_workspace!: 0, create_project!: 1]

  @png <<137, 80, 78, 71, 0, 255>>
  @old ~U[2026-01-01 00:00:00Z]

  setup do
    dir = Path.join(System.tmp_dir!(), "barkifact-sweep-" <> Ecto.UUID.generate())
    prior = Application.get_env(:barkpark, :media_upload_dir)
    Application.put_env(:barkpark, :media_upload_dir, dir)

    on_exit(fn ->
      Application.put_env(:barkpark, :media_upload_dir, prior)
      File.rm_rf(dir)
    end)

    workspace = create_workspace!()
    project = create_project!(workspace)
    {:ok, dataset} = Tenancy.create_dataset(project, %{slug: "production", name: "Production"})

    {:ok, _} =
      Tenancy.set_workspace_plugin_settings(workspace.id, %{"barkifact" => %{"enabled" => true}})

    raw = "barkifact-sweep-" <> Ecto.UUID.generate()
    {:ok, token} = Auth.create_token(raw, "sweep", "production", ~w(read write admin), nil)
    {:ok, _} = TenancyAuth.create_membership(workspace.id, token.id, "owner", "api_token")

    %{
      dir: dir,
      dataset: dataset,
      token: raw,
      root: "/w/#{workspace.slug}/p/#{project.slug}/v1/barkifacts"
    }
  end

  test "a dry run reports old orphans and deletes nothing; apply deletes only them", ctx do
    v1 = publish(ctx, [binary("a.png", @png)])
    _v2 = update(ctx, v1, [binary("a.png", @png <> @png)])
    named = blobs(ctx)
    assert length(named) == 2

    old_orphan = orphan!(ctx, @old)
    young_orphan = orphan!(ctx, DateTime.utc_now())
    other_dataset = orphan!(ctx, @old, Ecto.UUID.generate())
    for key <- named, do: age!(ctx, key, @old)

    assert {:ok, dry} = Sweep.run()
    assert dry.mode == :dry_run
    assert dry.orphans == 2 and dry.too_young == 1 and dry.deleted == 0
    assert Enum.sort(dry.sample) == Enum.sort([old_orphan, other_dataset])
    assert length(blobs(ctx)) == 5

    assert {:ok, applied} = Sweep.run(apply: true)
    assert applied.mode == :applied and applied.deleted == 2 and applied.failed == 0

    # The live version's blob and the kept revision's blob stay, and so does
    # the orphan too young to tell from a publish in flight.
    assert Enum.sort(blobs(ctx)) == Enum.sort([young_orphan | named])
  end

  test "min_age_hours below one hour is raised to one", ctx do
    young = orphan!(ctx, DateTime.add(DateTime.utc_now(), -600, :second))
    assert {:ok, %{orphans: 0, too_young: 1}} = Sweep.run(apply: true, min_age_hours: 0)
    assert blobs(ctx) == [young]
  end

  test "the release entry is a dry run unless told to apply", ctx do
    orphan = orphan!(ctx, @old)

    out =
      capture_io(fn ->
        send(self(), Release.sweep_plugin_blobs(boot: fn -> :ok end))
      end)

    assert_received [{"barkifact", {:ok, %{mode: :dry_run, orphans: 1}}}]
    assert out =~ "dry run"
    assert out =~ orphan
    assert blobs(ctx) == [orphan]

    capture_io(fn -> Release.sweep_plugin_blobs(boot: fn -> :ok end, apply: true) end)
    assert blobs(ctx) == []
  end

  # ── helpers ────────────────────────────────────────────────────────────────

  defp orphan!(ctx, at, dataset_id \\ nil) do
    key =
      "barkifact/#{dataset_id || ctx.dataset.id}/" <>
        Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)

    path = Path.join(ctx.dir, key)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, "orphan")
    age!(ctx, key, at)
    key
  end

  defp age!(ctx, key, at),
    do: File.touch!(Path.join(ctx.dir, key), DateTime.to_unix(at))

  defp blobs(ctx) do
    Path.wildcard(Path.join([ctx.dir, "barkifact", "**"]))
    |> Enum.filter(&File.regular?/1)
    |> Enum.map(&Path.relative_to(&1, ctx.dir))
  end

  defp publish(ctx, files) do
    request(:post, ctx.root, ctx.token, %{"entry" => "<title>Sweep</title>", "files" => files})
    |> json_response(201)
  end

  defp update(ctx, receipt, files) do
    request(:put, ctx.root <> "/" <> receipt["id"], ctx.token, %{
      "files" => files,
      "ifRev" => receipt["rev"]
    })
    |> json_response(200)
  end

  defp binary(path, bytes),
    do: %{
      "path" => path,
      "contentType" => "image/png",
      "size" => byte_size(bytes),
      "base64" => Base.encode64(bytes)
    }

  defp request(method, path, token, attrs) do
    scoped_conn()
    |> put_req_header("accept", "application/json")
    |> put_req_header("authorization", "Bearer " <> token)
    |> put_req_header("content-type", "application/json")
    |> dispatch(BarkparkWeb.Endpoint, method, path, Jason.encode!(attrs))
  end
end
