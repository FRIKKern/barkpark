defmodule Barkpark.Media.Storage.ShareSweepUnpublishedTest do
  @moduledoc """
  The sweep's `unpublished` case (#36425).

  Before #36607 unpublishing a media folder kept its share link on, so the
  public URL went on serving the draft and its unpublished edits. Each test
  unpublishes a shared folder and sets the link back on, as the old code left
  it, then sweeps.

  A link shared on a draft-only folder is the sharer's choice (#36607): one on
  a folder never published, or shared again after the unpublish, stays on.
  """
  use BarkparkWeb.ConnCase, async: false

  import ExUnit.CaptureIO
  import Barkpark.TenancyFixtures

  alias Barkpark.Content
  alias Barkpark.Content.Writer.CollectionShare
  alias Barkpark.Media.Storage.{Share, ShareSweep}
  alias Barkpark.{Release, Repo}

  @type_name "mediaCollection"
  @draft_title "Unpublished edit"

  setup do
    ws = create_workspace!()
    proj = create_project!(ws)
    dataset = "sweep-unpub-#{System.unique_integer([:positive])}"
    %{ds: dataset, ws: ws, proj: proj, scope: [workspace_id: ws.id, project_id: proj.id]}
  end

  test "an unpublished folder's live link is reported, then turned off by apply",
       %{ds: ds, ws: ws, proj: proj, scope: scope} do
    token = unpublished_with_live_link!(ds, scope, "gone")

    # Another workspace's published folder with the same id is not touched.
    ws_b = create_workspace!()
    scope_b = [workspace_id: ws_b.id, project_id: create_project!(ws_b).id]
    published!(ds, scope_b, "gone")
    assert {:ok, %{token: token_b}} = Share.create("gone", ds, scope_b)
    link_b = link("gone", ds, ws_b.id)

    # The old code's state: the link serves the draft.
    assert {:ok, %{doc_id: "drafts.gone"}} = Share.resolve(token, ds)

    assert %{"result" => %{"collection" => %{"title" => @draft_title}}} =
             json_response(share_get(ds, token), 200)

    assert %{drifted: [], duplicated: [], unpublished: [row]} =
             plan = ShareSweep.plan(dataset: ds)

    assert row == %{dataset: ds, workspace_id: ws.id, project_id: proj.id, doc_id: "gone"}
    refute inspect(plan) =~ token

    before = draft("gone", ds)

    assert {:ok, %{turned_off: 1, skipped: 0, errors: []}} =
             ShareSweep.turn_off_unpublished(dataset: ds)

    after_ = draft("gone", ds)
    assert after_.content["shareLink"] == Map.put(before.content["shareLink"], "enabled", false)
    assert Map.delete(after_.content, "shareLink") == Map.delete(before.content, "shareLink")
    assert after_.rev != before.rev

    assert {:error, :expired} = Share.resolve(token, ds)
    conn = share_get(ds, token)
    assert conn.status == 410
    refute conn.resp_body =~ @draft_title

    assert link("gone", ds, ws_b.id) == link_b
    assert {:ok, %{doc_id: "gone"}} = Share.resolve(token_b, ds)

    assert %{unpublished: []} = ShareSweep.plan(dataset: ds)
    assert {:ok, %{turned_off: 0, skipped: 0}} = ShareSweep.turn_off_unpublished(dataset: ds)
  end

  test "a draft-only folder shared by choice is left alone", %{ds: ds, scope: scope} do
    # Never published: no unpublish in its history.
    draft_only!(ds, scope, "never")
    assert {:ok, %{token: never}} = Share.create("drafts.never", ds, scope)

    # Shared again on the draft after the unpublish: a new token.
    old = unpublished_with_live_link!(ds, scope, "again")
    assert {:ok, %{token: again}} = Share.create("drafts.again", ds, scope)
    assert again != old

    assert %{unpublished: []} = ShareSweep.plan(dataset: ds)
    assert {:ok, %{turned_off: 0, skipped: 0}} = ShareSweep.turn_off_unpublished(dataset: ds)

    assert {:ok, %{doc_id: "drafts.never"}} = Share.resolve(never, ds)
    assert {:ok, %{doc_id: "drafts.again"}} = Share.resolve(again, ds)
  end

  test "an expired or a disabled link on an unpublished folder is left alone",
       %{ds: ds, scope: scope} do
    expired = unpublished_with_live_link!(ds, scope, "expired")
    past = DateTime.utc_now() |> DateTime.add(-60, :second) |> DateTime.to_iso8601()
    set_draft_link!(ds, "expired", %{"expiresAt" => past})

    disabled = unpublished_with_live_link!(ds, scope, "disabled")
    set_draft_link!(ds, "disabled", %{"enabled" => false})

    rows = for id <- ~w(expired disabled), into: %{}, do: {id, draft(id, ds)}

    assert %{unpublished: []} = ShareSweep.plan(dataset: ds)
    assert {:ok, %{turned_off: 0, skipped: 0}} = ShareSweep.turn_off_unpublished(dataset: ds)

    for {id, row} <- rows, do: assert(draft(id, ds) == row)
    assert {:error, :expired} = Share.resolve(expired, ds)
    assert {:error, :expired} = Share.resolve(disabled, ds)
  end

  test "Barkpark.Release.media_share_sweep reports names with the project and no token",
       %{ds: ds, ws: ws, proj: proj, scope: scope} do
    token = unpublished_with_live_link!(ds, scope, "door")

    # A token copied onto another workspace's folder: the duplicate listing.
    ws_b = create_workspace!()
    proj_b = create_project!(ws_b)
    published!(ds, [workspace_id: ws_b.id, project_id: proj_b.id], "copy")
    published!(ds, scope, "dup")
    assert {:ok, %{token: dup}} = Share.create("dup", ds, scope)
    plant_link!(ds, ws_b.id, "copy", link("dup", ds, ws.id))

    report = capture_io(fn -> send(self(), release_sweep(dataset: ds)) end)
    assert_received %{plan: %{unpublished: [%{doc_id: "door"}]}, stats: nil}
    assert report =~ "unpublished  1"
    assert report =~ "  unpublished #{ds}/#{ws.id}/#{proj.id}/door"
    assert report =~ "#{ds}/#{ws.id}/#{proj.id}/dup"
    assert report =~ "#{ds}/#{ws_b.id}/#{proj_b.id}/copy"
    assert report =~ "Report only"
    refute report =~ token
    refute report =~ dup
    assert {:ok, %{doc_id: "drafts.door"}} = Share.resolve(token, ds)

    applied = capture_io(fn -> send(self(), release_sweep(dataset: ds, apply: true)) end)
    assert_received %{stats: %{turned_off: 1, reset: 0, skipped: 0, errors: []}}
    assert applied =~ "turned off   1"
    refute applied =~ token
    refute applied =~ dup
    assert {:error, :expired} = Share.resolve(token, ds)
  end

  # The sweep turns a link off with unpublish's own write (#36607), so the
  # helper's guard covers it too: it refuses a row that is not `drafts.<id>`
  # (`media_share_unpublish_test.exs`). The call is traced, not replaced: the
  # real helper writes and the link is off afterwards.
  test "the sweep turns the link off through the unpublish helper", %{ds: ds, scope: scope} do
    token = unpublished_with_live_link!(ds, scope, "via")

    {stats, calls} =
      helper_calls(fn -> ShareSweep.turn_off_unpublished(dataset: ds) end)

    assert {:ok, %{turned_off: 1, skipped: 0, errors: []}} = stats

    assert [[%{doc_id: "drafts.via", content: %{"shareLink" => %{"enabled" => true}}}]] =
             calls

    assert %{"token" => ^token, "enabled" => false} = draft("via", ds).content["shareLink"]
    assert {:error, :expired} = Share.resolve(token, ds)

    # No second, local copy of the write is left to drift from the helper's.
    refute function_exported?(Code.ensure_loaded!(ShareSweep), :turn_off_draft, 1)
  end

  # The arguments of every `CollectionShare.turn_off_at_unpublish/1` call made
  # while `fun` ran in this process. A tracer process collects them, and every
  # trace message is delivered before they are read.
  defp helper_calls(fun) do
    me = self()
    mfa = {CollectionShare, :turn_off_at_unpublish, 1}
    Code.ensure_loaded!(CollectionShare)
    collector = spawn_link(fn -> collect([]) end)
    :erlang.trace(me, true, [:call, {:tracer, collector}])
    assert :erlang.trace_pattern(mfa, true, []) == 1

    try do
      out = fun.()
      ref = :erlang.trace_delivered(me)
      receive do: ({:trace_delivered, ^me, ^ref} -> :ok)
      send(collector, {:calls, me})
      receive do: ({:calls, calls} -> {out, calls})
    after
      :erlang.trace(me, false, [:call])
      :erlang.trace_pattern(mfa, false, [])
    end
  end

  defp collect(calls) do
    receive do
      {:trace, _pid, :call, {_m, _f, args}} -> collect([args | calls])
      {:calls, to} -> send(to, {:calls, Enum.reverse(calls)})
    end
  end

  defp release_sweep(opts), do: Release.media_share_sweep([boot: fn -> :ok end] ++ opts)

  defp share_get(ds, token), do: scoped_conn() |> get("/v1/media/#{ds}/share/#{token}")

  # Published, shared, edited, unpublished; the link left on as before #36607.
  defp unpublished_with_live_link!(ds, scope, id) do
    published!(ds, scope, id)
    assert {:ok, %{token: token}} = Share.create(id, ds, scope)
    edit = %{"doc_id" => id, "title" => @draft_title, "content" => %{"kind" => "folder"}}
    assert {:ok, _} = Content.upsert_document(@type_name, edit, ds, scope)
    assert {:ok, _} = Content.unpublish_document(id, @type_name, ds, scope)
    set_draft_link!(ds, id, %{"enabled" => true})
    token
  end

  defp published!(ds, scope, id) do
    attrs = %{"doc_id" => id, "title" => "Folder", "content" => %{"kind" => "folder"}}
    assert {:ok, _} = Content.create_document(@type_name, attrs, ds, scope)
    assert {:ok, _} = Content.publish_document(id, @type_name, ds, scope)
  end

  defp draft_only!(ds, scope, id) do
    attrs = %{"doc_id" => id, "title" => "Folder", "content" => %{"kind" => "folder"}}

    assert {:ok, %{doc_id: "drafts." <> _}} =
             Content.create_document(@type_name, attrs, ds, scope)
  end

  defp draft(id, ds) do
    Repo.get_by!(Content.Document, dataset: ds, type: @type_name, doc_id: "drafts." <> id)
  end

  defp link(doc_id, ds, ws_id) do
    Repo.query!(
      "SELECT content->'shareLink' FROM documents WHERE dataset = $1 AND type = $2 " <>
        "AND doc_id = $3 AND workspace_id = $4::text::uuid",
      [ds, @type_name, doc_id, ws_id]
    ).rows
    |> then(fn [[link]] -> link end)
  end

  defp set_draft_link!(ds, id, fields) do
    %{num_rows: 1} =
      Repo.query!(
        "UPDATE documents SET content = jsonb_set(content, '{shareLink}', " <>
          "content->'shareLink' || $4::jsonb) WHERE dataset = $1 AND type = $2 AND doc_id = $3",
        [ds, @type_name, "drafts." <> id, fields]
      )
  end

  # The copy a dataset import made before #36444: the link carried verbatim.
  defp plant_link!(ds, ws_id, id, link) do
    %{num_rows: 1} =
      Repo.query!(
        "UPDATE documents SET content = content || jsonb_build_object('shareLink', $4::jsonb) " <>
          "WHERE dataset = $1 AND workspace_id = $2::text::uuid AND doc_id = $3",
        [ds, ws_id, id, link]
      )
  end
end

defmodule Barkpark.Media.Storage.ShareSweepUnpublishedRaceTest do
  @moduledoc """
  The `unpublished` sweep racing a new share of the same draft-only folder.

  The share holds the folder's identity lock in an open transaction and makes
  a new token. The sweep has already listed the folder. It must wait on that
  lock and then see the new token was not on the folder at its unpublish, so
  the new link, the sharer's choice, stays on.
  """
  use Barkpark.ConcurrencyCase, async: false

  alias Barkpark.Content
  alias Barkpark.Content.Broadcast
  alias Barkpark.Media.Storage.{Share, ShareSweep}

  @type_name "mediaCollection"
  @id "sweep-unpub-race"

  test "a sweep waiting on a new share leaves the new link on", %{dataset: ds} do
    {workspace, project} = Barkpark.TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: workspace.id, project_id: project.id]
    folder = %{"doc_id" => @id, "title" => "Folder", "content" => %{"kind" => "folder"}}

    assert {:ok, _} = Content.create_document(@type_name, folder, ds, scope)
    assert {:ok, _} = Content.publish_document(@id, @type_name, ds, scope)
    assert {:ok, %{token: old}} = Share.create(@id, ds, scope)
    assert {:ok, _} = Content.unpublish_document(@id, @type_name, ds, scope)

    # The link left on, as before #36607.
    %{num_rows: 1} =
      Repo.query!(
        "UPDATE documents SET content = jsonb_set(content, '{shareLink,enabled}', 'true') " <>
          "WHERE dataset = $1 AND doc_id = $2",
        [ds, "drafts." <> @id]
      )

    assert %{unpublished: [%{doc_id: @id}]} = ShareSweep.plan(dataset: ds)

    parent = self()

    race =
      Task.async(fn ->
        run_concurrently(2, fn
          0 ->
            send(parent, {:sharer, self()})
            assert_receive {:sweeper, sweeper, backend}, 10_000

            Broadcast.with_deferred_queue(fn ->
              Repo.transaction(fn ->
                %{rows: [[mine]]} = Repo.query!("SELECT pg_backend_pid()")
                assert {:ok, %{token: fresh}} = Share.create("drafts." <> @id, ds, scope)
                send(sweeper, :sweep)
                send(parent, {:sweeper_waits_on, blocked_on(backend, mine)})
                fresh
              end)
            end)

          1 ->
            %{rows: [[backend]]} = Repo.query!("SELECT pg_backend_pid()")
            send(parent, {:sweeper, self(), backend})
            assert_receive :sweep, 10_000
            ShareSweep.turn_off_unpublished(dataset: ds)
        end)
      end)

    assert_receive {:sharer, sharer}, 10_000
    assert_receive {:sweeper, sweeper, backend}, 10_000
    send(sharer, {:sweeper, sweeper, backend})

    runs = Task.await(race, 30_000)
    assert_genuinely_concurrent!(runs)
    [%{result: {:ok, fresh}}, %{result: {:ok, stats}}] = runs

    # The sweep queued on the folder lock, before it held any row.
    assert_receive {:sweeper_waits_on, "advisory"}, 1_000
    assert %{turned_off: 0, skipped: 1, errors: []} = stats

    assert {:error, :not_found} = Share.resolve(old, ds)
    assert {:ok, %{doc_id: "drafts." <> @id}} = Share.resolve(fresh, ds)
  end

  # The lock type `backend` waits for once Postgres reports `blocker` blocking it.
  defp blocked_on(backend, blocker) do
    Enum.find_value(1..250, fn _ ->
      case Repo.query!(
             """
             SELECT l.locktype FROM pg_locks l
             WHERE l.pid = $1 AND NOT l.granted
               AND $2 = ANY(pg_blocking_pids($1))
             LIMIT 1
             """,
             [backend, blocker]
           ).rows do
        [[locktype]] ->
          locktype

        [] ->
          Process.sleep(20)
          nil
      end
    end)
  end
end
