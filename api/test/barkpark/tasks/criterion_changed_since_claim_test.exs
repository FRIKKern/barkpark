defmodule Barkpark.Tasks.CriterionChangedSinceClaimTest do
  @moduledoc """
  A CRITERION CHANGED AFTER THE CLAIM IS CONFIRMED BY A SECOND READER BEFORE
  THE TASK CAN CLOSE (task-f029755fe1bf75c2, #28352).

  Case seen 2026-11-22 (task-84eaacf53c52c88e): a criterion's words changed
  after the claim, it was stamped met, and the task closed `done` on the
  observed revision alone. `--amend` already asked for a second worker, but only
  of the amender's own close; any other write that changed the words asked for
  nothing. Every path below changes the words after the claim and must meet the
  same bar: a confirmation from someone other than the writer, whoever closes.
  """

  use Barkpark.DataCase, async: true

  alias Barkpark.{Content, Repo, Tasks, TenancyFixtures}
  alias Barkpark.Content.Document
  alias Barkpark.Tasks.{AmendmentConfirmation, Close, Internal, Stamp}

  import Ecto.Query, only: [from: 2]

  @dataset "production"

  @c0 "the importer keeps every heading"
  @c1 "docs updated"
  @new_c0 "the importer keeps every heading and every table"
  @evidence "PR #24999 merged to main as 9b76b4bfc9"

  setup do
    {ws, project} = TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: project.id]

    for schema_def <- Tasks.schema_definitions(@dataset) do
      attrs =
        schema_def
        |> Map.from_struct()
        |> Map.drop([:__meta__, :id, :inserted_at, :updated_at])
        |> Map.new(fn {k, v} -> {to_string(k), v} end)

      {:ok, _} = Content.upsert_schema(attrs, @dataset, scope)
    end

    %{scope: scope}
  end

  defp new_task!(scope, criteria \\ [@c0, @c1]) do
    doc_id = "changed-since-claim-#{System.unique_integer([:positive])}"

    {:ok, task} =
      Content.create_document(
        "task",
        %{
          "doc_id" => doc_id,
          "title" => doc_id,
          "content" => %{
            "kind" => "task",
            "lifecycle_status" => "open",
            "description" => "a row whose criterion gets reworded after the claim",
            "acceptance_criteria" =>
              Enum.map(criteria, &%{"criterion" => &1, "met" => false, "evidence" => ""})
          }
        },
        @dataset,
        scope
      )

    task
  end

  defp claim!(task, scope, worker \\ "builder") do
    {:ok, claimed} = Tasks.claim_by_id(task.doc_id, worker, scope)
    claimed.content["claim"]["epoch"]
  end

  defp reload(task), do: Repo.get!(Document, task.id)
  defp entry(task, i), do: Enum.at(reload(task).content["acceptance_criteria"], i)

  defp amend!(task, worker, epoch, opts \\ []) do
    {:ok, _} =
      Stamp.stamp(task.id, worker,
        observed_epoch: epoch,
        criterion: 0,
        criterion_text: Keyword.get(opts, :from, @c0),
        observed_rev: Keyword.get(opts, :rev),
        outcome: {:amend, {Keyword.get(opts, :to, @new_c0), "the old wording missed tables"}}
      )
  end

  # THE DOCUMENT DOOR: a createOrReplace of the published row carrying new
  # words. No amendment record, no signer.
  defp doc_door_rewrite!(task, scope, to \\ @new_c0) do
    doc = reload(task)

    criteria =
      List.update_at(doc.content["acceptance_criteria"], 0, &Map.put(&1, "criterion", to))

    {:ok, _} =
      Content.upsert_document(
        "task",
        %{
          "doc_id" => doc.doc_id,
          "title" => doc.title,
          "content" => Map.put(doc.content, "acceptance_criteria", criteria)
        },
        @dataset,
        scope
      )

    :ok
  end

  # ANY OTHER WRITE: the row updated in place under its rev, the way a write
  # that bypasses every door would leave it.
  defp raw_rewrite!(task, to \\ @new_c0) do
    doc = reload(task)

    criteria =
      List.update_at(doc.content["acceptance_criteria"], 0, &Map.put(&1, "criterion", to))

    {1, _} =
      from(d in Document, where: d.id == ^doc.id and d.rev == ^doc.rev)
      |> Repo.update_all(
        set: [
          content: Map.put(doc.content, "acceptance_criteria", criteria),
          rev: Internal.generate_rev()
        ]
      )

    :ok
  end

  defp met(task, epoch, text \\ @new_c0, index \\ 0) do
    Stamp.stamp(task.id, "builder",
      observed_epoch: epoch,
      criterion: index,
      criterion_text: text,
      outcome: {:met, @evidence}
    )
  end

  defp confirm(task, worker, text \\ @new_c0) do
    Stamp.stamp(task.id, worker,
      observed_epoch: 0,
      criterion: 0,
      criterion_text: text,
      observed_rev: reload(task).rev,
      outcome: {:confirm, "read the new wording against the importer tests"}
    )
  end

  defp close_done(task, epoch, worker \\ "builder") do
    Close.close(task.id, worker,
      observed_epoch: epoch,
      lifecycle_status: "done",
      observed_rev: reload(task).rev
    )
  end

  defp both_met!(task, epoch, c0 \\ @new_c0) do
    {:ok, _} = met(task, epoch, c0, 0)
    {:ok, _} = met(task, epoch, @c1, 1)
  end

  describe "a claim records the words it read" do
    test "one digest per criterion, in list order", %{scope: scope} do
      task = new_task!(scope)
      claim!(task, scope)

      assert reload(task).content["claim"]["criterion_digests"] ==
               [AmendmentConfirmation.digest(@c0), AmendmentConfirmation.digest(@c1)]
    end
  end

  for {path, rewrite} <- [doc_door: :doc_door, raw_write: :raw] do
    describe "words changed after the claim by the #{path} (no amendment record)" do
      test "the done close is refused, and the holder cannot confirm their own reading",
           %{scope: scope} do
        task = new_task!(scope)
        epoch = claim!(task, scope)

        case unquote(rewrite) do
          :doc_door -> doc_door_rewrite!(task, scope)
          :raw -> raw_rewrite!(task)
        end

        both_met!(task, epoch)
        rev = reload(task).rev

        assert {:error, {:amendment_unconfirmed, [0]}} = close_done(task, epoch)
        assert reload(task).rev == rev
        assert reload(task).content["lifecycle_status"] == "in_progress"

        assert {:error, :self_confirmation} = confirm(task, "builder")
        assert {:error, :self_confirmation} = confirm(task, " Builder​")
        assert {:error, {:amendment_unconfirmed, [0]}} = close_done(task, epoch)
      end

      test "closes once a different worker confirms the new words", %{scope: scope} do
        task = new_task!(scope)
        epoch = claim!(task, scope)

        case unquote(rewrite) do
          :doc_door -> doc_door_rewrite!(task, scope)
          :raw -> raw_rewrite!(task)
        end

        both_met!(task, epoch)

        assert {:ok, _} = confirm(task, "reviewer")

        assert [%{"worker" => "reviewer", "amendment" => 0, "criterion_digest" => digest}] =
                 entry(task, 0)["confirmations"]

        assert digest == AmendmentConfirmation.digest(@new_c0)

        assert {:ok, closed} = close_done(task, epoch)
        assert closed.content["lifecycle_status"] == "done"
      end

      test "a confirmation of earlier words does not cover a later rewrite", %{scope: scope} do
        task = new_task!(scope)
        epoch = claim!(task, scope)
        later = @new_c0 <> " and every list"

        case unquote(rewrite) do
          :doc_door -> doc_door_rewrite!(task, scope)
          :raw -> raw_rewrite!(task)
        end

        assert {:ok, _} = confirm(task, "reviewer")

        case unquote(rewrite) do
          :doc_door -> doc_door_rewrite!(task, scope, later)
          :raw -> raw_rewrite!(task, later)
        end

        both_met!(task, epoch, later)

        assert {:error, {:amendment_unconfirmed, [0]}} = close_done(task, epoch)
        assert {:ok, _} = confirm(task, "reviewer", later)
        assert {:ok, _} = close_done(task, epoch)
      end
    end
  end

  describe "words changed after the claim by --amend" do
    test "a lease renewal keeps the claim-time words, so the amendment still needs a reader",
         %{scope: scope} do
      task = new_task!(scope)
      epoch = claim!(task, scope)

      amend!(task, "builder", epoch)
      renewed = claim!(task, scope)
      assert renewed > epoch

      assert reload(task).content["claim"]["criterion_digests"] ==
               [AmendmentConfirmation.digest(@c0), AmendmentConfirmation.digest(@c1)]

      assert {:error, {:amendment_unconfirmed, [0]}} = met(task, renewed)
      assert {:ok, _} = confirm(task, "reviewer")
      both_met!(task, renewed)
      assert {:ok, closed} = close_done(task, renewed)
      assert closed.content["lifecycle_status"] == "done"
    end

    test "the holder's own amendment still needs a different worker", %{scope: scope} do
      task = new_task!(scope)
      epoch = claim!(task, scope)

      both_met!(task, epoch, @c0)
      amend!(task, "builder", epoch)

      assert {:error, {:amendment_unconfirmed, [0]}} = close_done(task, epoch)
      assert {:error, :self_confirmation} = confirm(task, "builder")
      assert {:ok, _} = confirm(task, "reviewer")
      assert {:ok, _} = close_done(task, epoch)
    end

    test "the amendment records the words it wrote", %{scope: scope} do
      task = new_task!(scope)
      epoch = claim!(task, scope)
      amend!(task, "builder", epoch)

      assert [%{"criterion_digest" => digest, "worker" => "builder"}] =
               entry(task, 0)["amendments"]

      assert digest == AmendmentConfirmation.digest(@new_c0)
    end
  end

  describe "a close whose criteria did not change after the claim is unchanged" do
    test "no change at all", %{scope: scope} do
      task = new_task!(scope)
      epoch = claim!(task, scope)
      both_met!(task, epoch, @c0)

      assert {:ok, closed} = close_done(task, epoch)
      assert closed.content["lifecycle_status"] == "done"
    end

    test "words changed BEFORE the claim were read by the claimer", %{scope: scope} do
      task = new_task!(scope)
      doc_door_rewrite!(task, scope)
      epoch = claim!(task, scope)
      both_met!(task, epoch)

      assert {:ok, _} = close_done(task, epoch)
    end

    test "an amendment BEFORE the claim was read by the claimer", %{scope: scope} do
      task = new_task!(scope)
      amend!(task, "lead", 0, rev: reload(task).rev)
      epoch = claim!(task, scope)
      both_met!(task, epoch)

      assert {:ok, _} = close_done(task, epoch)
    end

    test "a blocked close is not a seal", %{scope: scope} do
      task = new_task!(scope)
      epoch = claim!(task, scope)
      doc_door_rewrite!(task, scope)
      both_met!(task, epoch)

      assert {:ok, _} =
               Close.close(task.id, "builder",
                 observed_epoch: epoch,
                 lifecycle_status: "blocked",
                 reason: "waiting on a reader",
                 observed_rev: reload(task).rev
               )
    end

    test "a never-changed criterion still has nothing to confirm", %{scope: scope} do
      task = new_task!(scope)
      claim!(task, scope)

      assert {:error, :nothing_to_confirm} = confirm(task, "reviewer", @c0)
    end
  end

  describe "the predicate" do
    test "a criterion seeded past the claim-time list is new, not changed" do
      claim = %{"worker" => "builder", "criterion_digests" => [AmendmentConfirmation.digest(@c0)]}

      list = [
        %{"criterion" => @c0, "met" => true},
        %{"criterion" => "a seeded criterion", "met" => true}
      ]

      assert AmendmentConfirmation.unconfirmed_since_claim(list, claim) == []
    end

    test "an unmet changed criterion is the criteria gate's business, not this one" do
      claim = %{"worker" => "builder", "criterion_digests" => [AmendmentConfirmation.digest(@c0)]}

      assert AmendmentConfirmation.unconfirmed_since_claim(
               [%{"criterion" => @new_c0, "met" => false}],
               claim
             ) == []

      assert AmendmentConfirmation.unconfirmed_since_claim(
               [%{"criterion" => @new_c0, "met" => true}],
               claim
             ) == [0]
    end

    test "a claim from before the digests falls back to an amendment stamped under it" do
      claim = %{"worker" => "builder", "ts_iso" => "2026-11-22T10:00:00Z"}

      amended = fn ts ->
        [
          %{
            "criterion" => @new_c0,
            "met" => true,
            "amendments" => [%{"worker" => "lead", "ts" => ts}]
          }
        ]
      end

      assert AmendmentConfirmation.unconfirmed_since_claim(
               amended.("2026-11-22T11:00:00Z"),
               claim
             ) ==
               [0]

      assert AmendmentConfirmation.unconfirmed_since_claim(
               amended.("2026-11-22T09:00:00Z"),
               claim
             ) ==
               []
    end
  end
end
