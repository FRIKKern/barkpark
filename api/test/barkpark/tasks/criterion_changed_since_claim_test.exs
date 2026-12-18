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
        outcome: {:amend, {Keyword.get(opts, :to, @new_c0), "the old wording missed tables"}},
        caller_token_id: Keyword.get(opts, :caller_token_id),
        caller_user_id: Keyword.get(opts, :caller_user_id)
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

      # The claimed row records the rewrite (no caller here, so no one is
      # named), never the token the body claimed.
      assert %{"digest" => _} = by = entry(task, 0)["rewritten_by"]
      refute Map.has_key?(by, "token")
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

  # ── R2 review: the eight ways still round the rule (task-f029755fe1bf75c2) ──

  # THE OTHER DOCUMENT DOOR: create/replace (`Content.create_document/4`) of
  # the row that already exists.
  defp create_door_write(task, scope, criteria, opts) do
    doc = reload(task)

    Content.create_document(
      "task",
      %{
        "doc_id" => doc.doc_id,
        "title" => doc.title,
        "content" => Map.put(doc.content, "acceptance_criteria", criteria)
      },
      @dataset,
      scope ++ opts
    )
  end

  defp met_as!(task, worker, epoch, pairs) do
    for {text, i} <- pairs do
      {:ok, _} =
        Stamp.stamp(task.id, worker,
          observed_epoch: epoch,
          criterion: i,
          criterion_text: text,
          outcome: {:met, @evidence}
        )
    end
  end

  defp make_legacy!(task) do
    doc = reload(task)

    legacy =
      Map.drop(doc.content["claim"], ["criterion_digests", "criteria_read_at", "claimed_at"])

    {1, _} =
      from(d in Document, where: d.id == ^doc.id)
      |> Repo.update_all(set: [content: Map.put(doc.content, "claim", legacy)])

    legacy
  end

  describe "R2 P1-1: create/replace stamps the writer like upsert does" do
    test "Bob replaces Alice's claimed draft; his rewrite is his, a forged one is stripped",
         %{scope: scope} do
      bob = Ecto.UUID.generate()
      carol = Ecto.UUID.generate()
      task = new_task!(scope)
      epoch = claim!(task, scope, "alice")

      criteria =
        List.update_at(
          reload(task).content["acceptance_criteria"],
          0,
          &Map.merge(&1, %{
            "criterion" => @new_c0,
            "rewritten_by" => %{"token" => carol, "digest" => CriteriaReview.digest(@new_c0)}
          })
        )

      assert {:ok, _} = create_door_write(task, scope, criteria, token_caller(bob, nil))
      assert %{"token" => ^bob} = entry(task, 0)["rewritten_by"]

      met_as!(task, "alice", epoch, [{@new_c0, 0}, {@c1, 1}])
      assert {:error, {:amendment_unconfirmed, [0]}} = close_done(task, epoch, "alice")
      assert {:error, :self_confirmation} = confirm(task, "dave", @new_c0, caller_token_id: bob)
      assert {:ok, _} = confirm(task, "carol", @new_c0, caller_token_id: carol)
      assert {:ok, _} = close_done(task, epoch, "alice")
    end

    test "a birth through create never keeps a body's rewritten_by", %{scope: scope} do
      doc_id = "changed-since-claim-#{System.unique_integer([:positive])}"

      {:ok, born} =
        Content.create_document(
          "task",
          %{
            "doc_id" => doc_id,
            "title" => doc_id,
            "content" => %{
              "kind" => "task",
              "lifecycle_status" => "open",
              "description" => "born with a forged writer",
              "acceptance_criteria" => [
                %{
                  "criterion" => @c0,
                  "met" => false,
                  "evidence" => "",
                  "rewritten_by" => %{
                    "token" => "someone",
                    "digest" => CriteriaReview.digest(@c0)
                  }
                }
              ]
            }
          },
          @dataset,
          scope
        )

      refute Map.has_key?(hd(born.content["acceptance_criteria"]), "rewritten_by")
    end
  end

  describe "R2 P1-2: duplicate wording is matched one for one" do
    test "Alice claims [A, B], Bob writes [B, B]: Bob confirms neither copy", %{scope: scope} do
      bob = Ecto.UUID.generate()
      carol = Ecto.UUID.generate()
      task = new_task!(scope)
      epoch = claim!(task, scope, "alice")

      criteria = [
        %{"criterion" => @c1, "met" => false, "evidence" => ""},
        %{"criterion" => @c1, "met" => false, "evidence" => ""}
      ]

      {:ok, _} = doc_door_write(task, scope, criteria, token_caller(bob, nil))

      assert [nil, %{"token" => ^bob}] =
               Enum.map(reload(task).content["acceptance_criteria"], & &1["rewritten_by"])

      met_as!(task, "alice", epoch, [{@c1, 0}, {@c1, 1}])
      assert {:error, {:amendment_unconfirmed, [1]}} = close_done(task, epoch, "alice")

      for i <- [0, 1] do
        assert {:error, :self_confirmation} =
                 confirm(task, "dave", @c1, index: i, caller_token_id: bob)
      end

      assert {:error, {:amendment_unconfirmed, [1]}} = close_done(task, epoch, "alice")
      assert {:ok, _} = confirm(task, "carol", @c1, index: 0, caller_token_id: carol)
      assert {:ok, _} = close_done(task, epoch, "alice")
    end
  end

  describe "R2 P1-3: a document rewrite under a legacy claim is seen" do
    test "legacy claim, Bob rewrites through the document door: close needs a reader",
         %{scope: scope} do
      bob = Ecto.UUID.generate()
      carol = Ecto.UUID.generate()
      task = new_task!(scope)
      epoch = claim!(task, scope, "alice")
      make_legacy!(task)

      doc_door_rewrite!(task, scope, @new_c0, token_caller(bob, nil))
      assert %{"token" => ^bob} = entry(task, 0)["rewritten_by"]

      met_as!(task, "alice", epoch, [{@new_c0, 0}, {@c1, 1}])
      assert {:error, {:amendment_unconfirmed, [0]}} = close_done(task, epoch, "alice")
      assert {:error, :self_confirmation} = confirm(task, "dave", @new_c0, caller_token_id: bob)
      assert {:ok, _} = confirm(task, "carol", @new_c0, caller_token_id: carol)
      assert {:ok, _} = close_done(task, epoch, "alice")
    end
  end

  describe "R2 P1-4: a release keeps the holder as a writer" do
    test "Alice rewrites unattributed, releases, cannot confirm, reclaims: still refused",
         %{scope: scope} do
      task = new_task!(scope)
      epoch = claim!(task, scope, "alice")
      raw_rewrite!(task)
      met_as!(task, "alice", epoch, [{@new_c0, 0}, {@c1, 1}])

      {:ok, _} = Tasks.release(task.id, "alice", observed_epoch: epoch)
      assert reload(task).content["claim"]["baseline_holders"] == ["alice"]
      assert {:error, :self_confirmation} = confirm(task, "alice")

      epoch = claim!(task, scope, "alice")
      assert {:error, {:amendment_unconfirmed, [0]}} = close_done(task, epoch, "alice")
      assert {:error, :self_confirmation} = confirm(task, "alice")

      # A different reclaimer: the released holder still cannot read their own.
      {:ok, _} = Tasks.release(task.id, "alice", observed_epoch: epoch)
      epoch = claim!(task, scope, "bob")
      assert {:error, :self_confirmation} = confirm(task, "alice")
      assert {:ok, _} = confirm(task, "reviewer")
      assert {:ok, _} = close_done(task, epoch, "bob")
    end

    test "the released holder list cannot be moved by a document write", %{scope: scope} do
      task = new_task!(scope)
      epoch = claim!(task, scope, "alice")
      raw_rewrite!(task)
      {:ok, _} = Tasks.release(task.id, "alice", observed_epoch: epoch)
      doc = reload(task)

      assert {:error, {:invalid_task_content, %{"claim" => [message]}}} =
               doc_door_write(task, scope, doc.content["acceptance_criteria"], [], %{
                 "claim" => Map.put(doc.content["claim"], "baseline_holders", [])
               })

      assert message =~ "baseline_holders"
    end

    test "a release with nothing unconfirmed adds no holder list", %{scope: scope} do
      task = new_task!(scope)
      epoch = claim!(task, scope, "alice")
      {:ok, _} = Tasks.release(task.id, "alice", observed_epoch: epoch)
      refute Map.has_key?(reload(task).content["claim"], "baseline_holders")
    end
  end

  describe "R2 P1-5: an amendment is signed by its caller, not only its worker name" do
    test "under the claim: the amender's token cannot confirm as another worker",
         %{scope: scope} do
      token = Ecto.UUID.generate()
      user = Ecto.UUID.generate()
      task = new_task!(scope)
      epoch = claim!(task, scope)
      amend!(task, "builder", epoch, caller_token_id: token, caller_user_id: user)

      assert [%{"authenticated_token_id" => ^token, "authenticated_user_id" => ^user}] =
               entry(task, 0)["amendments"]

      assert {:error, :self_confirmation} =
               confirm(task, "reviewer", @new_c0, caller_token_id: token)

      assert {:error, :self_confirmation} =
               confirm(task, "reviewer", @new_c0,
                 caller_token_id: Ecto.UUID.generate(),
                 caller_user_id: user
               )

      assert {:error, :self_confirmation} = confirm(task, "reviewer")
      assert {:ok, _} = confirm(task, "reviewer", @new_c0, caller_token_id: Ecto.UUID.generate())
      both_met!(task, epoch)
      assert {:ok, _} = close_done(task, epoch)
    end

    test "on an unclaimed row: the same token under another name is the amender",
         %{scope: scope} do
      token = Ecto.UUID.generate()
      task = new_task!(scope)
      amend!(task, "builder", 0, rev: reload(task).rev, caller_token_id: token)

      assert {:error, :self_confirmation} =
               confirm(task, "reviewer", @new_c0, caller_token_id: token)

      assert {:ok, _} = confirm(task, "reviewer", @new_c0, caller_token_id: Ecto.UUID.generate())
    end
  end

  describe "R2 P2-6: a confirmation binds to the exact read time" do
    setup do
      %{
        claim: %{
          "worker" => "builder",
          "criterion_digests" => [CriteriaReview.digest(@c0)],
          "claimed_at" => "2026-11-22T10:00:00Z"
        }
      }
    end

    defp confirmed_entry(read_at) do
      record =
        %{
          "amendment" => 0,
          "worker" => "reviewer",
          "criterion_digest" => CriteriaReview.digest(@new_c0)
        }

      record = if read_at, do: Map.put(record, "read_at", read_at), else: record
      [Map.put(met_entry(@new_c0), "confirmations", [record])]
    end

    test "no criteria_read_at: only the claim start counts, never any time", %{claim: claim} do
      assert CriteriaReview.unconfirmed_since_claim(
               confirmed_entry("1999-01-01T00:00:00Z"),
               claim
             ) ==
               [0]

      assert CriteriaReview.unconfirmed_since_claim(confirmed_entry(nil), claim) == [0]

      assert CriteriaReview.unconfirmed_since_claim(
               confirmed_entry("2026-11-22T10:00:00Z"),
               claim
             ) == []
    end

    test "the stamp verb records the claim start when the claim has no read time",
         %{scope: scope} do
      task = new_task!(scope)
      epoch = claim!(task, scope)
      legacy = make_legacy!(task)
      doc_door_rewrite!(task, scope, @new_c0, token_caller(Ecto.UUID.generate(), nil))
      assert {:ok, _} = confirm(task, "reviewer", @new_c0, caller_token_id: Ecto.UUID.generate())
      assert [%{"read_at" => read_at}] = entry(task, 0)["confirmations"]
      assert read_at == legacy["ts_iso"]
      both_met!(task, epoch)
      assert {:ok, _} = close_done(task, epoch)
    end
  end

  describe "R2 P2-7: an amender whose words were overwritten is not held to them" do
    defp digestless(ts, extra \\ %{}),
      do: Map.merge(%{"worker" => "lead", "ts" => ts, "superseded_criterion" => @c0}, extra)

    test "a digestless amendment overwritten by a later document rewrite blocks no one" do
      entry = %{
        "criterion" => @new_c0,
        "amendments" => [digestless("2026-11-22T10:00:00Z")],
        "rewritten_by" => %{
          "token" => "bob",
          "digest" => CriteriaReview.digest(@new_c0),
          "at" => "2026-11-22T11:00:00Z"
        }
      }

      assert Barkpark.Tasks.AmendmentConfirmation.awaiting_amender(entry) == nil

      assert Barkpark.Tasks.AmendmentConfirmation.awaiting_amender(
               Map.delete(entry, "rewritten_by")
             ) ==
               "lead"
    end

    test "a digestless amendment whose words were reverted blocks no one" do
      entry = %{"criterion" => @c0, "amendments" => [digestless("2026-11-22T10:00:00Z")]}
      assert Barkpark.Tasks.AmendmentConfirmation.awaiting_amender(entry) == nil
    end

    test "the holder whose old amendment was overwritten stamps and closes after a reader",
         %{scope: scope} do
      bob = Ecto.UUID.generate()
      task = new_task!(scope)

      raw_criteria!(task, [
        %{
          "criterion" => @new_c0,
          "met" => false,
          "evidence" => "",
          "amendments" => [digestless(DateTime.utc_now() |> DateTime.to_iso8601())]
        },
        %{"criterion" => @c1, "met" => false, "evidence" => ""}
      ])

      epoch = claim!(task, scope, "lead")
      later = @new_c0 <> " and every list"
      doc_door_rewrite!(task, scope, later, token_caller(bob, nil))

      met_as!(task, "lead", epoch, [{later, 0}, {@c1, 1}])
      assert {:error, {:amendment_unconfirmed, [0]}} = close_done(task, epoch, "lead")
      assert {:ok, _} = confirm(task, "lead", later, caller_token_id: Ecto.UUID.generate())
      assert {:ok, _} = close_done(task, epoch, "lead")
    end
  end

  describe "R2 P2-8: a confirmation without a token never answers an attributed rewrite" do
    test "a tokenless caller with some other user id is refused", %{scope: scope} do
      bob = Ecto.UUID.generate()
      task = new_task!(scope)
      epoch = claim!(task, scope, "alice")
      doc_door_rewrite!(task, scope, @new_c0, token_caller(bob, Ecto.UUID.generate()))
      met_as!(task, "alice", epoch, [{@new_c0, 0}, {@c1, 1}])

      assert {:error, :self_confirmation} =
               confirm(task, "dave", @new_c0, caller_user_id: Ecto.UUID.generate())

      assert {:error, {:amendment_unconfirmed, [0]}} = close_done(task, epoch, "alice")
    end

    test "a record without a token does not count at close" do
      claim = %{
        "worker" => "alice",
        "criterion_digests" => [CriteriaReview.digest(@c0)],
        "criteria_read_at" => "2026-11-22T10:00:00Z"
      }

      list = [
        met_entry(@new_c0)
        |> Map.put("rewritten_by", %{
          "token" => "bob",
          "digest" => CriteriaReview.digest(@new_c0),
          "at" => "2026-11-22T11:00:00Z"
        })
        |> Map.put("confirmations", [
          %{
            "amendment" => 0,
            "worker" => "dave",
            "criterion_digest" => CriteriaReview.digest(@new_c0),
            "read_at" => "2026-11-22T10:00:00Z",
            "authenticated_user_id" => "someone"
          }
        ])
      ]

      assert CriteriaReview.unconfirmed_since_claim(list, claim) == [0]
    end
  end

  # ── R3 review: five more ways round the second reader (task-f029755fe1bf75c2) ──

  @old_c1 "docs touched"

  # [A, B] where B was written by `lead`'s signed --amend BEFORE the claim.
  defp signed_b_before_claim!(scope, lead_token) do
    task = new_task!(scope, [@c0, @old_c1])

    {:ok, _} =
      Stamp.stamp(task.id, "lead",
        observed_epoch: 0,
        criterion: 1,
        criterion_text: @old_c1,
        observed_rev: reload(task).rev,
        outcome: {:amend, {@c1, "docs must be updated, not touched"}},
        caller_token_id: lead_token
      )

    task
  end

  # Bob turns A into B through the document door: [B, B].
  defp bob_writes_b_b!(task, scope, bob) do
    criteria =
      List.update_at(
        reload(task).content["acceptance_criteria"],
        0,
        &Map.put(&1, "criterion", @c1)
      )

    {:ok, _} = doc_door_write(task, scope, criteria, token_caller(bob, nil))
  end

  describe "R3 P1-1: an older amendment never shadows a later rewrite of the same words" do
    test "[A, B(signed before the claim)] -> [B, B] by Bob: Bob confirms neither copy",
         %{scope: scope} do
      {bob, carol} = {Ecto.UUID.generate(), Ecto.UUID.generate()}
      task = signed_b_before_claim!(scope, Ecto.UUID.generate())
      epoch = claim!(task, scope, "alice")
      bob_writes_b_b!(task, scope, bob)

      for i <- [0, 1] do
        assert {:error, :self_confirmation} =
                 confirm(task, "dave", @c1, index: i, caller_token_id: bob)
      end

      met_as!(task, "alice", epoch, [{@c1, 0}, {@c1, 1}])
      assert {:error, {:amendment_unconfirmed, [_]}} = close_done(task, epoch, "alice")
      assert {:ok, _} = confirm(task, "carol", @c1, index: 0, caller_token_id: carol)
      assert {:ok, _} = close_done(task, epoch, "alice")
    end

    test "the rewrite stamped on the amended copy is its writer, not the amender" do
      claim = %{
        "worker" => "alice",
        "criterion_digests" => [CriteriaReview.digest(@c0), CriteriaReview.digest(@c1)],
        "criteria_read_at" => "2026-11-22T10:00:00Z"
      }

      amended =
        met_entry(@c1)
        |> Map.put("amendments", [
          %{
            "worker" => "lead",
            "ts" => "2026-11-22T09:00:00Z",
            "criterion_digest" => CriteriaReview.digest(@c1),
            "authenticated_token_id" => "lead-token"
          }
        ])
        |> Map.put("rewritten_by", %{
          "token" => "bob",
          "digest" => CriteriaReview.digest(@c1),
          "at" => "2026-11-22T11:00:00Z"
        })

      list = [met_entry(@c1), amended]
      bob = %{"worker" => "dave", "token" => "bob", "user" => nil}
      assert Barkpark.Tasks.AmendmentConfirmation.current_amendment(amended) == nil
      assert CriteriaReview.confirmable(list, 0, claim, bob) == :self
      assert CriteriaReview.confirmable(list, 1, claim, bob) == :self
    end
  end

  describe "R3 P1-2: a document write cannot drop a signed record" do
    test "the amender's token cannot confirm after a write that drops the amendment",
         %{scope: scope} do
      token = Ecto.UUID.generate()
      task = new_task!(scope)
      epoch = claim!(task, scope)
      amend!(task, "builder", epoch, caller_token_id: token)

      for key <- ["amendments", "confirmations"] do
        entry0 = entry(task, 0) |> Map.put_new("confirmations", [])
        entry0 = if key == "confirmations", do: entry0, else: Map.delete(entry0, key)

        criteria =
          reload(task).content["acceptance_criteria"]
          |> List.replace_at(0, entry0)

        if key == "confirmations" do
          assert {:ok, _} =
                   confirm(task, "reviewer", @new_c0, caller_token_id: Ecto.UUID.generate())

          stripped = List.update_at(criteria, 0, &Map.delete(&1, "confirmations"))

          assert {:error, {:invalid_task_content, %{"acceptance_criteria" => [message]}}} =
                   doc_door_write(task, scope, stripped)

          assert message =~ "drops confirmations"
        else
          assert {:error, {:invalid_task_content, %{"acceptance_criteria" => [message]}}} =
                   doc_door_write(task, scope, criteria)

          assert message =~ "drops amendments"

          assert {:error, :self_confirmation} =
                   confirm(task, "reviewer", @new_c0, caller_token_id: token)
        end
      end
    end
  end

  describe "R3 P1-3: a TTL reap keeps the legacy claim's start and holder" do
    test "legacy claim, Bob rewrites, the lease is reaped, Alice reclaims: close needs a reader",
         %{scope: scope} do
      bob = Ecto.UUID.generate()
      task = new_task!(scope)
      epoch = claim!(task, scope, "alice")
      make_legacy!(task)
      doc = reload(task)
      start = DateTime.utc_now() |> DateTime.add(-600, :second) |> DateTime.to_iso8601()

      {1, _} =
        from(d in Document, where: d.id == ^doc.id)
        |> Repo.update_all(set: [content: put_in(doc.content, ["claim", "ts_iso"], start)])

      doc_door_rewrite!(task, scope, @new_c0, token_caller(bob, nil))
      met_as!(task, "alice", epoch, [{@new_c0, 0}, {@c1, 1}])

      Barkpark.Tasks.TtlSweeper.sweep(300)
      reaped = reload(task).content["claim"]

      assert {nil, "alice", ^start} =
               {reaped["worker"], reaped["previous_worker"], reaped["claimed_at"]}

      assert reaped["baseline_holders"] == ["alice"]

      epoch = claim!(task, scope, "alice")
      assert {:error, {:amendment_unconfirmed, [0]}} = close_done(task, epoch, "alice")
      assert {:error, :self_confirmation} = confirm(task, "dave", @new_c0, caller_token_id: bob)
      assert {:ok, _} = confirm(task, "carol", @new_c0, caller_token_id: Ecto.UUID.generate())
      assert {:ok, _} = close_done(task, epoch, "alice")
    end
  end

  describe "R3 P2-4: a pre-claim digestless amender reads a raw rewrite" do
    test "lead amended before the claim, a raw write rewords it after: lead confirms",
         %{scope: scope} do
      task = new_task!(scope)
      amended = DateTime.utc_now() |> DateTime.add(-60, :second) |> DateTime.to_iso8601()

      raw_criteria!(task, [
        %{
          "criterion" => @new_c0,
          "met" => false,
          "evidence" => "",
          "amendments" => [%{"worker" => "lead", "ts" => amended, "superseded_criterion" => @c0}]
        },
        %{"criterion" => @c1, "met" => false, "evidence" => ""}
      ])

      epoch = claim!(task, scope, "alice")
      later = @new_c0 <> " and every list"
      raw_rewrite!(task, later)
      met_as!(task, "alice", epoch, [{later, 0}, {@c1, 1}])

      assert {:error, {:amendment_unconfirmed, [0]}} = close_done(task, epoch, "alice")
      assert {:error, :self_confirmation} = confirm(task, "alice", later)
      assert {:ok, _} = confirm(task, "lead", later)
      assert {:ok, _} = close_done(task, epoch, "alice")
    end
  end

  describe "R3 P2-5: who wrote a copy before the claim reads the new copy" do
    test "[A, B(signed by lead before the claim)] -> [B, B] by Bob: lead confirms Bob's B",
         %{scope: scope} do
      lead = Ecto.UUID.generate()
      task = signed_b_before_claim!(scope, lead)
      epoch = claim!(task, scope, "alice")
      bob_writes_b_b!(task, scope, Ecto.UUID.generate())
      met_as!(task, "alice", epoch, [{@c1, 0}, {@c1, 1}])

      assert {:error, {:amendment_unconfirmed, [_]}} = close_done(task, epoch, "alice")
      assert {:ok, _} = confirm(task, "lead", @c1, index: 0, caller_token_id: lead)
      assert {:ok, _} = close_done(task, epoch, "alice")
    end
  end

  # ── R4 review: three more ways round the second reader (task-f029755fe1bf75c2) ──

  # The holder amends A -> C under token `t`: [C(amendment by t), B].
  defp amended_by!(scope, t) do
    task = new_task!(scope)
    epoch = claim!(task, scope)
    amend!(task, "builder", epoch, caller_token_id: t)
    {task, epoch}
  end

  defp refused(result) do
    assert {:error, {:invalid_task_content, %{"acceptance_criteria" => [message]}}} = result
    message
  end

  describe "R4 P1-1: a signed record stays with its criterion" do
    test "C's amendment moved onto B, both words kept: refused, and t still cannot confirm C",
         %{scope: scope} do
      t = Ecto.UUID.generate()
      {task, _epoch} = amended_by!(scope, t)
      [c, b] = reload(task).content["acceptance_criteria"]
      moved = [Map.delete(c, "amendments"), Map.put(b, "amendments", c["amendments"])]

      assert refused(doc_door_write(task, scope, moved)) =~ "off the criterion they belong to"
      assert entry(task, 0)["amendments"] == c["amendments"]
      assert {:error, :self_confirmation} = confirm(task, "reviewer", @new_c0, caller_token_id: t)
    end

    test "a confirmation split from its amendment is refused", %{scope: scope} do
      {task, _epoch} = amended_by!(scope, Ecto.UUID.generate())
      assert {:ok, _} = confirm(task, "reviewer", @new_c0, caller_token_id: Ecto.UUID.generate())
      [c, b] = reload(task).content["acceptance_criteria"]
      split = [Map.delete(c, "confirmations"), Map.put(b, "confirmations", c["confirmations"])]

      assert refused(doc_door_write(task, scope, split)) =~ "off the criterion they belong to"
    end

    test "whole criteria may move, and a reworded one keeps its records", %{scope: scope} do
      {task, _epoch} = amended_by!(scope, Ecto.UUID.generate())
      [c, b] = reload(task).content["acceptance_criteria"]

      assert {:ok, _} = doc_door_write(task, scope, [b, c])
      assert {:ok, _} = doc_door_write(task, scope, [b, Map.put(c, "criterion", @new_c0 <> "!")])
    end
  end

  describe "R4 P1-2: records cannot be hidden by reshaping or leaving out the list" do
    test "[record] rewritten as a bare record is refused", %{scope: scope} do
      {task, _epoch} = amended_by!(scope, Ecto.UUID.generate())
      assert {:ok, _} = confirm(task, "reviewer", @new_c0, caller_token_id: Ecto.UUID.generate())

      for key <- ["amendments", "confirmations"] do
        criteria =
          List.update_at(reload(task).content["acceptance_criteria"], 0, fn e ->
            Map.update!(e, key, &List.last/1)
          end)

        assert refused(doc_door_write(task, scope, criteria)) =~ "#{key} to something other"
      end
    end

    test "criteria left out or null drop the records they carried", %{scope: scope} do
      {task, _epoch} = amended_by!(scope, Ecto.UUID.generate())
      doc = reload(task)

      omitted =
        Content.upsert_document(
          "task",
          %{
            "doc_id" => doc.doc_id,
            "title" => doc.title,
            "content" => Map.delete(doc.content, "acceptance_criteria")
          },
          @dataset,
          scope
        )

      assert refused(omitted) =~ "drops amendments"
      assert refused(doc_door_write(task, scope, nil)) =~ "drops amendments"

      assert entry(task, 0)["amendments"] ==
               doc.content["acceptance_criteria"] |> hd() |> Map.get("amendments")
    end

    # A row an older write left holding `key` as a bare record (past the door).
    defp bare_record_row!(scope, key) do
      {task, _epoch} = amended_by!(scope, Ecto.UUID.generate())
      assert {:ok, _} = confirm(task, "reviewer", @new_c0, caller_token_id: Ecto.UUID.generate())

      listed = reload(task).content["acceptance_criteria"]
      raw_criteria!(task, List.update_at(listed, 0, &Map.update!(&1, key, fn [r] -> r end)))
      {task, listed}
    end

    for key <- ["amendments", "confirmations"] do
      test "a bare #{key} record already on the row cannot be dropped", %{scope: scope} do
        {task, listed} = bare_record_row!(scope, unquote(key))
        criteria = List.update_at(listed, 0, &Map.put(&1, unquote(key), []))

        assert refused(doc_door_write(task, scope, criteria)) =~ "drops #{unquote(key)}"
        assert is_map(entry(task, 0)[unquote(key)])
      end

      test "a bare #{key} record already on the row may be repaired to a list",
           %{scope: scope} do
        {task, listed} = bare_record_row!(scope, unquote(key))

        assert {:ok, _} = doc_door_write(task, scope, listed)
        assert entry(task, 0)[unquote(key)] == hd(listed)[unquote(key)]
      end
    end
  end

  describe "R4 P2-3: a legacy claim with claimed_at set to null keeps its start" do
    defp null_start!(task, start) do
      doc = reload(task)

      claim =
        doc.content["claim"]
        |> Map.drop(["criterion_digests", "criteria_read_at"])
        |> Map.merge(%{"claimed_at" => nil, "ts_iso" => start})

      {1, _} =
        from(d in Document, where: d.id == ^doc.id)
        |> Repo.update_all(set: [content: Map.put(doc.content, "claim", claim)])
    end

    test "renewal and pulse record the start the claim had", %{scope: scope} do
      task = new_task!(scope)
      claim!(task, scope)

      for renew <- [:claim, :pulse] do
        start = DateTime.utc_now() |> DateTime.add(-600, :second) |> DateTime.to_iso8601()
        null_start!(task, start)

        if renew == :claim,
          do: claim!(task, scope),
          else: {:ok, _} = Pulse.pulse(task.id, "builder", text: "still on it")

        assert {renew, reload(task).content["claim"]["claimed_at"]} == {renew, start}
      end
    end

    test "Bob rewrites, the lease is reaped, Alice reclaims: close needs a reader",
         %{scope: scope} do
      bob = Ecto.UUID.generate()
      task = new_task!(scope)
      epoch = claim!(task, scope, "alice")
      start = DateTime.utc_now() |> DateTime.add(-600, :second) |> DateTime.to_iso8601()
      null_start!(task, start)

      doc_door_rewrite!(task, scope, @new_c0, token_caller(bob, nil))
      met_as!(task, "alice", epoch, [{@new_c0, 0}, {@c1, 1}])

      Barkpark.Tasks.TtlSweeper.sweep(300)
      reaped = reload(task).content["claim"]
      assert {nil, ^start} = {reaped["worker"], reaped["claimed_at"]}

      epoch = claim!(task, scope, "alice")
      assert {:error, {:amendment_unconfirmed, [0]}} = close_done(task, epoch, "alice")
      assert {:error, :self_confirmation} = confirm(task, "dave", @new_c0, caller_token_id: bob)
      assert {:ok, _} = confirm(task, "carol", @new_c0, caller_token_id: Ecto.UUID.generate())
      assert {:ok, _} = close_done(task, epoch, "alice")
    end
  end
end
