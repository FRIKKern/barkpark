defmodule Barkpark.Content.Papers.BlockOpsChangeEventTest do
  @moduledoc """
  barkdown#218, at the Content layer: `change_event: :immediate` writes the
  block op's `mutation_events` row (and its opted-into revision) in the op's
  own transaction, so the event lives and dies with the row.
  """
  use Barkpark.DataCase, async: false

  import Barkpark.TenancyFixtures
  import Ecto.Query, only: [from: 2]
  import ExUnit.CaptureLog

  alias Barkpark.{Content, LabelFixtures, Repo}
  alias Barkpark.Content.{Document, MutationEvent}
  alias Barkpark.Content.Papers.ChangeEvents

  @dataset "production"

  setup do
    ws = create_workspace!("boce-#{System.unique_integer([:positive])}")
    proj = create_project!(ws)
    slug = "boce-#{System.unique_integer([:positive])}"

    {:ok, _} =
      LabelFixtures.paper_attrs(%{
        slug: slug,
        blocks: [
          %{
            "id" => "t",
            "type" => "heading",
            "level" => 1,
            "role" => "title",
            "locked" => true,
            "text" => "T"
          },
          %{"id" => "lead", "type" => "paragraph", "text" => "Lead"}
        ],
        workspace_id: ws.id,
        project_id: proj.id
      })
      |> Content.upsert_paper()

    scope = [workspace_id: ws.id, project_id: proj.id]
    %{slug: slug, scope: scope, ws: ws}
  end

  @immediate [change_event: :immediate, revision_action: "test-ops"]

  test "a before_commit refusal rolls back the row, its event and its revision", ctx do
    before = paper(ctx)
    events_before = events(ctx)
    revisions_before = revisions(ctx)

    opts =
      ctx.scope ++
        @immediate ++
        [if_rev: rev(before), before_commit: fn _saved -> {:error, :refused_by_test} end]

    assert {:error, :refused_by_test} =
             Content.apply_paper_block_ops(ctx.slug, [append("x")], @dataset, opts)

    assert paper(ctx).rev == before.rev
    assert events(ctx) == events_before
    assert revisions(ctx) == revisions_before
  end

  test "a failed event insert rolls back the op: row, rev and revision unchanged", ctx do
    before = paper(ctx)
    events_before = events(ctx)
    revisions_before = revisions(ctx)

    # `mutation_events.source` is varchar(255): a longer source makes the
    # event INSERT itself fail in the database, after the row UPDATE and the
    # revision insert have run in the same transaction.
    opts = ctx.scope ++ @immediate ++ [if_rev: rev(before), source: String.duplicate("s", 300)]

    assert_raise Postgrex.Error, ~r/too long|string_data_right_truncation/, fn ->
      Content.apply_paper_block_ops(ctx.slug, [append("doomed")], @dataset, opts)
    end

    after_fail = paper(ctx)
    assert after_fail.rev == before.rev
    assert after_fail.content == before.content
    assert events(ctx) == events_before
    assert revisions(ctx) == revisions_before
  end

  test "fan_out after commit logs and skips a write with no event id" do
    log =
      capture_log(fn ->
        assert :ok = ChangeEvents.fan_out(%Document{doc_id: "no-event", event_id: nil}, nil)
      end)

    assert log =~ "fan-out SKIPPED"
  end

  test "the event is already written when the before_commit check runs, inside the transaction",
       ctx do
    before = paper(ctx)
    events_before = events(ctx)
    test_pid = self()

    # The check runs before commit. The event must already be there: written
    # after commit (the old `announce`), it would not be.
    check = fn saved ->
      send(test_pid, {:in_tx, Repo.in_transaction?(), event_revs(ctx), saved.rev})
      :ok
    end

    opts = ctx.scope ++ @immediate ++ [if_rev: rev(before), before_commit: check]

    assert {:ok, _} = Content.apply_paper_block_ops(ctx.slug, [append("y")], @dataset, opts)

    assert_received {:in_tx, true, revs_at_check, saved_rev}
    assert saved_rev in revs_at_check

    after_op = paper(ctx)
    assert [new] = events(ctx) -- events_before
    assert {new.mutation, new.rev, new.previous_rev} == {"update", after_op.rev, before.rev}
    assert hd(revisions(ctx)).action == "test-ops"
  end

  test "a single op under :immediate writes one event; a stale ifRev writes none", ctx do
    before = paper(ctx)
    events_before = events(ctx)

    assert {:error, :precondition_failed} =
             Content.apply_paper_block_op(
               ctx.slug,
               append("stale"),
               @dataset,
               ctx.scope ++ @immediate ++ [if_rev: rev(before) + 1]
             )

    assert events(ctx) == events_before

    assert {:ok, _} =
             Content.apply_paper_block_op(
               ctx.slug,
               append("one"),
               @dataset,
               ctx.scope ++ @immediate
             )

    assert [%{mutation: "update", previous_rev: prev}] = events(ctx) -- events_before
    assert prev == before.rev
    assert hd(revisions(ctx)).action == "test-ops"
  end

  test "the canvas default (no :change_event) still writes no event at op time", ctx do
    events_before = events(ctx)
    revisions_before = revisions(ctx)

    assert {:ok, _} = Content.apply_paper_block_ops(ctx.slug, [append("c")], @dataset, ctx.scope)

    # The settled-burst event is an Oban job (#40), and no revision is asked for.
    assert events(ctx) == events_before
    assert revisions(ctx) == revisions_before
  end

  test "a request-identified batch writes one event; its replay writes none", ctx do
    before = paper(ctx)
    events_before = events(ctx)
    request_id = Ecto.UUID.generate()
    opts = ctx.scope ++ @immediate ++ [if_rev: rev(before)]

    assert {:ok, receipt, :applied} =
             Content.apply_paper_block_ops_once(
               ctx.slug,
               [append("once")],
               @dataset,
               request_id,
               "principal-test",
               opts
             )

    assert [_one] = events(ctx) -- events_before

    assert {:ok, ^receipt, :replayed} =
             Content.apply_paper_block_ops_once(
               ctx.slug,
               [append("once")],
               @dataset,
               request_id,
               "principal-test",
               opts
             )

    assert [_still_one] = events(ctx) -- events_before
  end

  defp append(id),
    do: %{"op" => "append-block", "block" => %{"id" => id, "type" => "paragraph", "text" => id}}

  defp paper(ctx), do: Content.get_paper(ctx.slug, @dataset, ctx.scope)
  defp rev(doc), do: get_in(doc.content, ["rev"])

  defp events(ctx) do
    Repo.all(
      from(e in MutationEvent,
        where: e.doc_id == ^ctx.slug and e.type == "paper" and e.workspace_id == ^ctx.ws.id,
        order_by: e.id
      )
    )
  end

  defp event_revs(ctx), do: Enum.map(events(ctx), & &1.rev)

  defp revisions(ctx), do: Content.list_revisions(ctx.slug, "paper", @dataset, ctx.scope)
end
