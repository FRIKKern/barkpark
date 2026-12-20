defmodule BarkparkWeb.PaperSeam2VerbsOpsTest do
  @moduledoc """
  The five seam 2 verbs (`place`, `relate`, `unrelate`, `pin-frame`,
  `turn-into`) save a paper over HTTP, end to end (journey CA02: Agility runs
  each verb against Barkpark and the document saves).

  Each verb runs its own golden (`priv/portable_doc/goldens/ops/<verb>.json`):
  the golden's `before` blocks become a paper under a locked title, the
  golden's op goes through the route, and the paper must read back with the
  golden's `after` block. Per route:

  - Bulldocs ingest, `POST /v1/plugins/bulldocs/papers/:slug/ops`, batch and
    single: the rev bumps, the receipt names the changed block, and the settled
    burst writes one `update` change event;
  - member token, `POST /w/:ws/p/:proj/v1/papers/:slug/ops`: the rev bumps,
    the change event is written at once, and the edit lands in history as an
    `api-ops` revision.

  A verb on a template-locked block is refused with the existing lock error,
  and the paper is left as it was.
  """
  use BarkparkWeb.ConnCase, async: false
  use Oban.Testing, repo: Barkpark.Repo

  import Barkpark.TenancyFixtures
  import Ecto.Query

  alias Barkpark.{Auth, Content, Repo}
  alias Barkpark.Content.MutationEvent
  alias Barkpark.Content.Papers.ChangeEvents.SettleWorker
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias Mix.Tasks.Barkpark.PortableDoc.GenPdParity.Pack

  # Set in config/test.exs.
  @token "barkpark-test-ingest-token"
  @dataset "production"
  @verbs ~w(place relate unrelate pin-frame turn-into)

  @title %{
    "id" => "t",
    "type" => "heading",
    "level" => 1,
    "role" => "title",
    "locked" => true,
    "text" => "Seam 2 verbs"
  }

  # The golden for `verb`, its op without the golden's own `ifRev` (the route's
  # guard is the body's `ifRev`), and the id of the block the op changes.
  defp golden(verb) do
    %{"before" => before, "op" => op, "after" => expected} =
      [Pack.dir(), "ops", "#{verb}.json"] |> Path.join() |> File.read!() |> Jason.decode!()

    op = Map.delete(op, "ifRev")
    target = op["section"] || op["id"]

    %{
      before: before["blocks"],
      op: op,
      expected: find(expected["blocks"], target),
      target: target
    }
  end

  defp find(blocks, id) when is_list(blocks) do
    Enum.find_value(blocks, fn block ->
      if block["id"] == id, do: block, else: find(block["blocks"], id)
    end)
  end

  defp find(_blocks, _id), do: nil

  defp seed!(slug, blocks, scope \\ %{}) do
    attrs =
      Map.merge(
        %{"slug" => slug, "title" => "Seam 2 verbs", "blocks" => [@title | blocks]},
        scope
      )

    {:ok, paper} = Content.upsert_paper(Barkpark.LabelFixtures.paper_attrs(attrs))
    paper
  end

  defp ingest_conn do
    scoped_conn()
    |> put_req_header("authorization", "Bearer #{@token}")
    |> put_req_header("content-type", "application/json")
  end

  # BPML cannot print the pin-frame golden's image. Use its caption as a
  # paragraph in both snapshots so both HTTP routes can pull a view.
  defp printable_golden("pin-frame" = verb) do
    %{before: [section], expected: expected} = fixture = golden(verb)

    caption = fn %{"id" => id, "alt" => alt} ->
      %{"id" => id, "type" => "paragraph", "content" => [%{"type" => "text", "value" => alt}]}
    end

    path = ["blocks", Access.at(-1)]

    %{
      fixture
      | before: [update_in(section, path, caption)],
        expected: update_in(expected, path, caption)
    }
  end

  defp printable_golden(verb), do: golden(verb)

  defp pulled_view(slug) do
    pull = get(scoped_conn(), "/papers/#{slug}/source", %{"format" => "bpml"})
    [view] = get_resp_header(pull, "x-bpml-view")
    view
  end

  defp ingest_path(slug), do: "/v1/plugins/bulldocs/papers/#{slug}/ops"

  defp events(slug) do
    from(e in MutationEvent, where: e.type == "paper" and e.doc_id == ^slug, order_by: e.id)
    |> Repo.all()
  end

  test "the goldens hold a changed block for each verb" do
    for verb <- @verbs do
      %{before: before, expected: expected, target: target} = golden(verb)
      assert is_map(expected), "#{verb}: the golden's after has no block #{target}"
      refute find(before, target) == expected, "#{verb}: the golden does not change #{target}"
    end
  end

  describe "Bulldocs ingest /ops" do
    for verb <- @verbs do
      @verb verb

      test "a batch #{verb} saves the paper, bumps the rev and writes one change event" do
        %{before: before, op: op, expected: expected, target: target} = printable_golden(@verb)
        slug = "seam2-batch-#{@verb}-#{System.unique_integer([:positive])}"
        rev = seed!(slug, before).content["rev"]
        [%{mutation: "create"}] = events(slug)

        body =
          ingest_conn()
          |> post(ingest_path(slug), %{
            "ops" => [op],
            "ifRev" => rev,
            "bpmlView" => pulled_view(slug)
          })
          |> json_response(200)

        assert body["ok"] == true
        assert body["block_ids"] == [target]
        assert is_integer(body["rev"]) and body["rev"] > rev

        saved = Content.get_paper(slug)
        assert saved.content["rev"] == body["rev"]
        assert find(saved.content["blocks"], target) == expected

        # The op writes its change event in its own transaction (no settle job).
        # The batch frame carries no pre-batch rev (BlockOps' batch effects), so
        # the event is checked by the rev it records.
        assert all_enqueued(worker: SettleWorker, args: %{"doc_id" => slug}) == []
        assert [_create, %{mutation: "update", rev: event_rev}] = events(slug)
        assert event_rev == saved.rev
      end

      test "a single #{verb} saves the paper and its receipt names the block" do
        %{before: before, op: op, expected: expected, target: target} = printable_golden(@verb)
        slug = "seam2-single-#{@verb}-#{System.unique_integer([:positive])}"
        rev = seed!(slug, before).content["rev"]

        body =
          ingest_conn()
          |> post(ingest_path(slug), Map.put(op, "bpmlView", pulled_view(slug)))
          |> json_response(200)

        assert body["op"] == @verb
        assert body["block_id"] == target
        assert body["rev"] > rev
        assert is_binary(body["fragment_html"])
        assert find(Content.get_paper(slug).content["blocks"], target) == expected
      end
    end

    test "turn-into on the locked title is refused with the lock error and writes nothing" do
      slug = "seam2-locked-#{System.unique_integer([:positive])}"
      paper = seed!(slug, golden("turn-into").before)

      op = %{
        "op" => "turn-into",
        "id" => "t",
        "type" => "paragraph",
        "map" => %{"text" => "text"}
      }

      body =
        ingest_conn()
        |> post(ingest_path(slug), %{"ops" => [op], "ifRev" => paper.content["rev"]})
        |> json_response(422)

      assert %{"error" => %{"code" => "locked_block", "op" => "turn-into", "target" => "t"}} =
               body

      assert Content.get_paper(slug).content == paper.content
      assert all_enqueued(worker: SettleWorker, args: %{"doc_id" => slug}) == []
    end
  end

  describe "member-token /v1/papers/:slug/ops" do
    setup do
      ws = create_workspace!("s2v-#{System.unique_integer([:positive])}")
      project = create_project!(ws)
      raw = "s2v-member-#{System.unique_integer([:positive])}"
      {:ok, member} = Auth.create_token(raw, "s2v-member", @dataset, ~w(read write publish))
      {:ok, _} = TenancyAuth.create_membership(ws.id, member.id, "member", "api_token")
      %{ws: ws, project: project, raw: raw}
    end

    test "a matching revision permits pin-frame on the fully visible native image", %{
      ws: ws,
      project: project,
      raw: raw
    } do
      %{before: before, op: op, expected: expected, target: target} = golden("pin-frame")
      slug = "seam2-image-#{System.unique_integer([:positive])}"
      paper = seed!(slug, before, %{"workspace_id" => ws.id, "project_id" => project.id})

      resp =
        scoped_conn()
        |> put_req_header("authorization", "Bearer #{raw}")
        |> put_req_header("content-type", "application/json")
        |> post("/w/#{ws.slug}/p/#{project.slug}/v1/papers/#{slug}/ops", %{
          "ops" => [op],
          "ifRev" => paper.content["rev"]
        })

      assert json_response(resp, 200)["rev"] == paper.content["rev"] + 1
      saved = Content.get_paper(slug, @dataset, workspace_id: ws.id, project_id: project.id)
      assert find(saved.content["blocks"], target) == expected
    end

    for verb <- @verbs do
      @verb verb

      test "#{verb} saves the paper and writes an api-ops revision", %{
        ws: ws,
        project: project,
        raw: raw
      } do
        %{before: before, op: op, expected: expected, target: target} = printable_golden(@verb)
        slug = "seam2-member-#{@verb}-#{System.unique_integer([:positive])}"
        scope = [workspace_id: ws.id, project_id: project.id]
        paper = seed!(slug, before, %{"workspace_id" => ws.id, "project_id" => project.id})
        rev = paper.content["rev"]
        {:ok, bytes} = Barkpark.Content.Papers.BpmlView.print(paper, @dataset)

        body =
          scoped_conn()
          |> put_req_header("authorization", "Bearer #{raw}")
          |> put_req_header("content-type", "application/json")
          |> post("/w/#{ws.slug}/p/#{project.slug}/v1/papers/#{slug}/ops", %{
            "ops" => [op],
            "ifRev" => rev,
            "bpmlView" => Barkpark.Content.Papers.BpmlView.hash(bytes)
          })
          |> json_response(200)

        assert body["blockIds"] == [target]
        assert body["rev"] > rev

        saved = Content.get_paper(slug, @dataset, scope)
        assert find(saved.content["blocks"], target) == expected
        assert [%{action: "api-ops"} | _] = Content.list_revisions(slug, "paper", @dataset, scope)
        # One discrete HTTP call announces its change event at once.
        assert [_create, %{mutation: "update", rev: event_rev}] = events(slug)
        assert event_rev == saved.rev
      end
    end
  end
end
