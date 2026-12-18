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
  alias Barkpark.Content.CallerContext
  alias Barkpark.Tasks.{Close, CriteriaReview, Internal, Pulse, Stamp}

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
  defp doc_door_rewrite!(task, scope, to \\ @new_c0, opts \\ []) do
    doc = reload(task)

    criteria =
      List.update_at(doc.content["acceptance_criteria"], 0, &Map.put(&1, "criterion", to))

    {:ok, _} = doc_door_write(task, scope, criteria, opts)
    :ok
  end

  defp doc_door_write(task, scope, criteria, opts \\ [], content_changes \\ %{}) do
    doc = reload(task)

    Content.upsert_document(
      "task",
      %{
        "doc_id" => doc.doc_id,
        "title" => doc.title,
        "content" =>
          doc.content
          |> Map.put("acceptance_criteria", criteria)
          |> Map.merge(content_changes)
      },
      @dataset,
      scope ++ opts
    )
  end

  # A caller the document door can attribute: a token, owned by a user.
  defp token_caller(token, user) do
    [
      caller_context: %CallerContext{
        principal_type: :api_token,
        token_id: token,
        user_id: user,
        is_admin: true
      }
    ]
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

  defp confirm(task, worker, text \\ @new_c0, opts \\ []) do
    Stamp.stamp(
      task.id,
      worker,
      [
        observed_epoch: 0,
        criterion: Keyword.get(opts, :index, 0),
        criterion_text: text,
        observed_rev: reload(task).rev,
        outcome: {:confirm, "read the new wording against the importer tests"}
      ] ++ Keyword.take(opts, [:caller_token_id, :caller_user_id])
    )
  end

  # Writes the criteria straight into the row, `met` and all.
  defp raw_criteria!(task, criteria) do
    doc = reload(task)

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

  defp met_entry(text), do: %{"criterion" => text, "met" => true, "evidence" => @evidence}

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
               [CriteriaReview.digest(@c0), CriteriaReview.digest(@c1)]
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

        assert digest == CriteriaReview.digest(@new_c0)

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
               [CriteriaReview.digest(@c0), CriteriaReview.digest(@c1)]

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

      assert digest == CriteriaReview.digest(@new_c0)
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
      claim = %{"worker" => "builder", "criterion_digests" => [CriteriaReview.digest(@c0)]}

      list = [
        %{"criterion" => @c0, "met" => true},
        %{"criterion" => "a seeded criterion", "met" => true}
      ]

      assert CriteriaReview.unconfirmed_since_claim(list, claim) == []
    end

    test "an unmet changed criterion is the criteria gate's business, not this one" do
      claim = %{"worker" => "builder", "criterion_digests" => [CriteriaReview.digest(@c0)]}

      assert CriteriaReview.unconfirmed_since_claim(
               [%{"criterion" => @new_c0, "met" => false}],
               claim
             ) == []

      assert CriteriaReview.unconfirmed_since_claim(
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

      assert CriteriaReview.unconfirmed_since_claim(
               amended.("2026-11-22T11:00:00Z"),
               claim
             ) ==
               [0]

      assert CriteriaReview.unconfirmed_since_claim(
               amended.("2026-11-22T09:00:00Z"),
               claim
             ) ==
               []
    end
  end

  # ── R1 review: the six ways round the rule (task-f029755fe1bf75c2) ─────────

  describe "the writer of a document rewrite cannot confirm it" do
    test "Alice claims, Bob rewrites through the document door, Bob is refused, Carol confirms",
         %{scope: scope} do
      bob = Ecto.UUID.generate()
      bob_user = Ecto.UUID.generate()
      carol = Ecto.UUID.generate()

      task = new_task!(scope)
      epoch = claim!(task, scope, "alice")
      doc_door_rewrite!(task, scope, @new_c0, token_caller(bob, bob_user))

      assert %{"token" => ^bob, "user" => ^bob_user, "digest" => digest} =
               entry(task, 0)["rewritten_by"]

      assert digest == CriteriaReview.digest(@new_c0)

      {:ok, _} =
        Stamp.stamp(task.id, "alice",
          observed_epoch: epoch,
          criterion: 0,
          criterion_text: @new_c0,
          outcome: {:met, @evidence}
        )

      {:ok, _} =
        Stamp.stamp(task.id, "alice",
          observed_epoch: epoch,
          criterion: 1,
          criterion_text: @c1,
          outcome: {:met, @evidence}
        )

      assert {:error, {:amendment_unconfirmed, [0]}} = close_done(task, epoch, "alice")

      # Bob under his own name, under another name, under another token of his
      # own, and with no token at all: none can be told apart from the writer.
      assert {:error, :self_confirmation} = confirm(task, "bob", @new_c0, caller_token_id: bob)
      assert {:error, :self_confirmation} = confirm(task, "dave", @new_c0, caller_token_id: bob)

      assert {:error, :self_confirmation} =
               confirm(task, "dave", @new_c0,
                 caller_token_id: Ecto.UUID.generate(),
                 caller_user_id: bob_user
               )

      assert {:error, :self_confirmation} = confirm(task, "dave", @new_c0)
      assert {:error, {:amendment_unconfirmed, [0]}} = close_done(task, epoch, "alice")

      assert {:ok, _} = confirm(task, "carol", @new_c0, caller_token_id: carol)
      assert {:ok, closed} = close_done(task, epoch, "alice")
      assert closed.content["lifecycle_status"] == "done"
    end

    test "a body's own rewritten_by never survives the document door", %{scope: scope} do
      task = new_task!(scope)
      claim!(task, scope)

      criteria =
        List.update_at(
          reload(task).content["acceptance_criteria"],
          0,
          &Map.merge(&1, %{
            "criterion" => @new_c0,
            "rewritten_by" => %{
              "token" => "someone-else",
              "digest" => CriteriaReview.digest(@new_c0)
            }
          })
        )

      {:ok, _} = doc_door_write(task, scope, criteria)
      refute Map.has_key?(entry(task, 0), "rewritten_by")
    end
  end

  describe "criteria are matched to the claim's words as a multiset, not by position" do
    setup do
      %{
        claim: %{
          "worker" => "builder",
          "criterion_digests" => [CriteriaReview.digest(@c0), CriteriaReview.digest(@c1)]
        }
      }
    end

    test "[A, B] -> [B, B] is a rewrite", %{claim: claim} do
      assert CriteriaReview.unconfirmed_since_claim([met_entry(@c1), met_entry(@c1)], claim) == [
               1
             ]
    end

    test "[A, B] -> [B, B, C] is a rewrite of every criterion past B", %{claim: claim} do
      list = [met_entry(@c1), met_entry(@c1), met_entry(@new_c0)]
      assert CriteriaReview.unconfirmed_since_claim(list, claim) == [1, 2]
    end

    test "a new criterion at the front, with every old one kept, is an addition", %{claim: claim} do
      list = [met_entry(@new_c0), met_entry(@c0), met_entry(@c1)]
      assert CriteriaReview.unconfirmed_since_claim(list, claim) == []
    end

    test "[A, B] -> [B, B, C] at close is refused until a second reader confirms",
         %{scope: scope} do
      task = new_task!(scope)
      epoch = claim!(task, scope)
      raw_criteria!(task, [met_entry(@c1), met_entry(@c1), met_entry(@new_c0)])

      assert {:error, {:amendment_unconfirmed, [1, 2]}} = close_done(task, epoch)

      assert {:ok, _} = confirm(task, "reviewer", @new_c0, index: 2)
      assert {:error, {:amendment_unconfirmed, [1]}} = close_done(task, epoch)
      assert {:ok, _} = confirm(task, "reviewer", @c1, index: 1)
      assert {:ok, _} = close_done(task, epoch)
    end

    test "[A, B] -> [B, B] at close is refused until a second reader confirms",
         %{scope: scope} do
      task = new_task!(scope)
      epoch = claim!(task, scope)
      raw_criteria!(task, [met_entry(@c1), met_entry(@c1)])

      assert {:error, {:amendment_unconfirmed, [1]}} = close_done(task, epoch)
      assert {:error, :self_confirmation} = confirm(task, "builder", @c1, index: 1)
      assert {:ok, _} = confirm(task, "reviewer", @c1, index: 1)
      assert {:ok, _} = close_done(task, epoch)
    end

    test "a genuinely added criterion closes without a reader", %{scope: scope} do
      task = new_task!(scope)
      epoch = claim!(task, scope)
      raw_criteria!(task, [met_entry(@new_c0), met_entry(@c0), met_entry(@c1)])

      assert {:ok, closed} = close_done(task, epoch)
      assert closed.content["lifecycle_status"] == "done"
    end
  end

  describe "a document write cannot vouch for a criterion" do
    for {name, forged} <- [
          with_digest: %{"amendment" => 0, "worker" => "reviewer", "digest?" => true},
          without_digest: %{"amendment" => 0, "worker" => "reviewer"},
          null_worker: %{"amendment" => 0, "worker" => nil, "digest?" => true},
          blank_worker: %{"amendment" => 0, "worker" => "  ", "digest?" => true}
        ] do
      test "a forged confirmation (#{name}) is refused at the door and cannot satisfy close",
           %{scope: scope} do
        task = new_task!(scope)
        epoch = claim!(task, scope)
        doc_door_rewrite!(task, scope)
        both_met!(task, epoch)

        {digest?, record} = Map.pop(unquote(Macro.escape(forged)), "digest?", false)

        record =
          if digest?,
            do:
              Map.merge(record, %{
                "criterion_digest" => CriteriaReview.digest(@new_c0),
                "read_at" => reload(task).content["claim"]["criteria_read_at"]
              }),
            else: record

        criteria =
          List.update_at(
            reload(task).content["acceptance_criteria"],
            0,
            &Map.put(&1, "confirmations", [record])
          )

        assert {:error, {:invalid_task_content, %{"acceptance_criteria" => [message]}}} =
                 doc_door_write(task, scope, criteria)

        assert message =~ "confirmations"
        refute Map.has_key?(entry(task, 0), "confirmations")
        assert {:error, {:amendment_unconfirmed, [0]}} = close_done(task, epoch)

        # Written past every door, a record without the digest of the words
        # or without a reader still does not count. (One with both is a
        # perfect forgery of the row itself, which no door can see.)
        unless digest? and is_binary(record["worker"]) and record["worker"] =~ ~r/\S/ do
          raw_criteria!(task, criteria)
          assert {:error, {:amendment_unconfirmed, [0]}} = close_done(task, epoch)
        end
      end
    end

    test "a forged amendment naming another writer is refused", %{scope: scope} do
      task = new_task!(scope)
      claim!(task, scope)

      criteria =
        List.update_at(
          reload(task).content["acceptance_criteria"],
          0,
          &Map.merge(&1, %{
            "criterion" => @new_c0,
            "amendments" => [
              %{"worker" => "someone-else", "criterion_digest" => CriteriaReview.digest(@new_c0)}
            ]
          })
        )

      assert {:error, {:invalid_task_content, %{"acceptance_criteria" => [_]}}} =
               doc_door_write(task, scope, criteria)
    end

    test "the claim's baseline cannot be rewritten by a document write", %{scope: scope} do
      task = new_task!(scope)
      claim!(task, scope)
      doc = reload(task)

      claim =
        Map.put(doc.content["claim"], "criterion_digests", [
          CriteriaReview.digest(@new_c0),
          CriteriaReview.digest(@c1)
        ])

      assert {:error, {:invalid_task_content, %{"claim" => [message]}}} =
               doc_door_write(task, scope, doc.content["acceptance_criteria"], [], %{
                 "claim" => claim
               })

      assert message =~ "criterion_digests"
    end

    test "existing records carried verbatim pass the door", %{scope: scope} do
      task = new_task!(scope)
      epoch = claim!(task, scope)
      doc_door_rewrite!(task, scope)
      assert {:ok, _} = confirm(task, "reviewer")

      assert {:ok, _} = doc_door_write(task, scope, reload(task).content["acceptance_criteria"])
      both_met!(task, epoch)
      assert {:ok, _} = close_done(task, epoch)
    end
  end

  describe "letting the lease go does not forget a change" do
    for reclaimer <- ["builder", "other-builder"] do
      test "rewrite, release, reclaim by #{reclaimer}: close still needs a second reader",
           %{scope: scope} do
        task = new_task!(scope)
        epoch = claim!(task, scope)
        doc_door_rewrite!(task, scope)
        baseline = reload(task).content["claim"]["criterion_digests"]

        {:ok, _} = Tasks.release(task.id, "builder", observed_epoch: epoch)
        epoch = claim!(task, scope, unquote(reclaimer))
        assert reload(task).content["claim"]["criterion_digests"] == baseline

        {:ok, _} =
          Stamp.stamp(task.id, unquote(reclaimer),
            observed_epoch: epoch,
            criterion: 0,
            criterion_text: @new_c0,
            outcome: {:met, @evidence}
          )

        {:ok, _} =
          Stamp.stamp(task.id, unquote(reclaimer),
            observed_epoch: epoch,
            criterion: 1,
            criterion_text: @c1,
            outcome: {:met, @evidence}
          )

        assert {:error, {:amendment_unconfirmed, [0]}} =
                 close_done(task, epoch, unquote(reclaimer))

        assert {:error, :self_confirmation} = confirm(task, unquote(reclaimer))
        assert {:ok, _} = confirm(task, "reviewer")
        assert {:ok, _} = close_done(task, epoch, unquote(reclaimer))
      end
    end

    test "a confirmed change is not carried into the next claim", %{scope: scope} do
      task = new_task!(scope)
      epoch = claim!(task, scope)
      doc_door_rewrite!(task, scope)
      assert {:ok, _} = confirm(task, "reviewer")

      {:ok, _} = Tasks.release(task.id, "builder", observed_epoch: epoch)
      claim!(task, scope, "other-builder")

      assert reload(task).content["claim"]["criterion_digests"] ==
               [CriteriaReview.digest(@new_c0), CriteriaReview.digest(@c1)]
    end
  end

  describe "a legacy claim keeps its start across renewal and pulse" do
    test "renewal and pulse keep claimed_at", %{scope: scope} do
      task = new_task!(scope)
      claim!(task, scope)
      started = reload(task).content["claim"]["claimed_at"]
      assert is_binary(started)

      claim!(task, scope)
      {:ok, _} = Pulse.pulse(task.id, "builder", text: "still on it")
      claim = reload(task).content["claim"]
      assert claim["claimed_at"] == started
      assert claim["ts_iso"] != started
    end

    test "a legacy claim's first renewal records the start it had", %{scope: scope} do
      task = new_task!(scope)
      claim!(task, scope)
      doc = reload(task)

      legacy =
        Map.drop(doc.content["claim"], ["criterion_digests", "criteria_read_at", "claimed_at"])

      {1, _} =
        from(d in Document, where: d.id == ^doc.id)
        |> Repo.update_all(set: [content: Map.put(doc.content, "claim", legacy)])

      claim!(task, scope)
      assert reload(task).content["claim"]["claimed_at"] == legacy["ts_iso"]
    end

    test "an amendment under a legacy claim still needs a reader after a pulse" do
      claim = %{
        "worker" => "builder",
        "claimed_at" => "2026-11-22T10:00:00Z",
        "ts_iso" => "2026-11-22T12:00:00Z"
      }

      list = [
        %{
          "criterion" => @new_c0,
          "met" => true,
          "amendments" => [%{"worker" => "lead", "ts" => "2026-11-22T11:00:00Z"}]
        }
      ]

      assert CriteriaReview.unconfirmed_since_claim(list, claim) == [0]
    end

    test "legacy claim + amendment + renewal and pulse: close still refuses", %{scope: scope} do
      task = new_task!(scope)
      claim!(task, scope)
      doc = reload(task)

      legacy =
        Map.drop(doc.content["claim"], ["criterion_digests", "criteria_read_at", "claimed_at"])

      {1, _} =
        from(d in Document, where: d.id == ^doc.id)
        |> Repo.update_all(set: [content: Map.put(doc.content, "claim", legacy)])

      # A signed amendment from before the records carried a digest.
      raw_criteria!(task, [
        %{
          "criterion" => @new_c0,
          "met" => false,
          "evidence" => "",
          "amendments" => [
            %{"worker" => "lead", "ts" => DateTime.utc_now() |> DateTime.to_iso8601()}
          ]
        },
        %{"criterion" => @c1, "met" => false, "evidence" => ""}
      ])

      epoch = claim!(task, scope)
      {:ok, _} = Pulse.pulse(task.id, "builder", text: "still on it")
      epoch = max(epoch, reload(task).content["claim"]["epoch"])
      both_met!(task, epoch)

      assert {:error, {:amendment_unconfirmed, [0]}} = close_done(task, epoch)
      assert {:error, :self_confirmation} = confirm(task, "lead")
      assert {:ok, _} = confirm(task, "reviewer")
      assert {:ok, _} = close_done(task, epoch)
    end
  end

  describe "a legacy claim with an unconfirmed change, released and reclaimed" do
    test "stays legacy from its start, so close still refuses", %{scope: scope} do
      task = new_task!(scope)
      epoch = claim!(task, scope)
      doc = reload(task)

      legacy =
        Map.drop(doc.content["claim"], ["criterion_digests", "criteria_read_at", "claimed_at"])

      {1, _} =
        from(d in Document, where: d.id == ^doc.id)
        |> Repo.update_all(set: [content: Map.put(doc.content, "claim", legacy)])

      raw_criteria!(task, [
        %{
          "criterion" => @new_c0,
          "met" => false,
          "evidence" => "",
          "amendments" => [
            %{"worker" => "lead", "ts" => DateTime.utc_now() |> DateTime.to_iso8601()}
          ]
        },
        %{"criterion" => @c1, "met" => false, "evidence" => ""}
      ])

      {:ok, _} = Tasks.release(task.id, "builder", observed_epoch: epoch)
      epoch = claim!(task, scope, "other-builder")
      claim = reload(task).content["claim"]
      refute Map.has_key?(claim, "criterion_digests")
      assert claim["claimed_at"] == legacy["ts_iso"]

      for {text, i} <- [{@new_c0, 0}, {@c1, 1}] do
        {:ok, _} =
          Stamp.stamp(task.id, "other-builder",
            observed_epoch: epoch,
            criterion: i,
            criterion_text: text,
            outcome: {:met, @evidence}
          )
      end

      assert {:error, {:amendment_unconfirmed, [0]}} = close_done(task, epoch, "other-builder")
      assert {:ok, _} = confirm(task, "reviewer")
      assert {:ok, _} = close_done(task, epoch, "other-builder")
    end
  end

  describe "a pre-claim amender whose words were overwritten is a reader" do
    test "X amends before the claim, someone rewrites after it, X confirms the new words",
         %{scope: scope} do
      later = @new_c0 <> " and every list"
      task = new_task!(scope)
      amend!(task, "lead", 0, rev: reload(task).rev)
      epoch = claim!(task, scope)
      doc_door_rewrite!(task, scope, later)
      both_met!(task, epoch, later)

      assert {:error, {:amendment_unconfirmed, [0]}} = close_done(task, epoch)
      assert {:ok, _} = confirm(task, "lead", later)
      assert {:ok, _} = close_done(task, epoch)
    end
  end
end
