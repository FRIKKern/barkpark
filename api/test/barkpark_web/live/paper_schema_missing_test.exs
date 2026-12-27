defmodule BarkparkWeb.PaperSchemaMissingTest do
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Barkpark.{Content, Repo}
  alias Barkpark.Content.{Document, Papers, SchemaDefinition}
  alias BarkparkWeb.Studio.StudioLive.Shared.Paper, as: SharedPaper
  alias BarkparkWeb.Studio.StudioLive.Shared.Paper.RefusedOps

  @dataset "production"
  @warning "Your changes were not saved. The settings for editing papers are missing here. Copy your text before you leave."

  defp schema! do
    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "paper",
          "title" => "Papers",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )
  end

  setup do
    schema!()
    slug = "paper-settings-#{System.unique_integer([:positive])}"

    {:ok, _} =
      Content.upsert_paper(
        Barkpark.LabelFixtures.paper_attrs(%{
          slug: slug,
          dataset: @dataset,
          title: "Orchard",
          blocks: [
            %{"id" => "fruit", "type" => "paragraph", "content" => prose("Red apple")}
          ]
        })
      )

    paper = Content.get_public_paper(slug, @dataset)
    assert Papers.reader_schema(paper, "paper", @dataset)
    %{slug: slug, paper: paper, conn: with_default_workspace_admin(scoped_conn(), @dataset)}
  end

  # Only in ConnCase's SQL sandbox. Account for the shared fallback too.
  defp without_settings(paper) do
    Repo.delete_all(
      from s in SchemaDefinition,
        where: s.name == "paper" and s.dataset == @dataset,
        where: is_nil(s.workspace_id) or s.workspace_id == ^paper.workspace_id
    )

    assert is_nil(Papers.reader_schema(paper, "paper", @dataset))
  end

  defp prose(text), do: [%{"type" => "text", "value" => text}]
  defp rev(view), do: :sys.get_state(view.pid).socket.assigns.paper_rev

  defp save(view, text, revision) do
    id = Ecto.UUID.generate()

    render_hook(view, "paper-ops", %{
      "request_id" => id,
      "if_rev" => revision,
      "container_kind" => "document",
      "container_run_ids" => ["fruit"],
      "ops" => [%{"op" => "patch-block", "id" => "fruit", "patch" => %{"content" => prose(text)}}]
    })

    assert_reply(view, %{request_id: ^id} = reply)
    reply
  end

  test "D: the reader keeps the text and declines Edit until a fresh load with settings", ctx do
    without_settings(ctx.paper)
    {:ok, view, _} = live(ctx.conn, "/papers/#{ctx.slug}")
    assert has_element?(view, "[data-paper-read-only]", RefusedOps.notice())
    refute has_element?(view, "#paper-edit-toggle")
    assert render_click(view, "paper-toggle-edit", %{}) =~ "Red apple"
    refute has_element?(view, ".bp-paper-editor")
    schema!()
    {:ok, fresh, _} = live(ctx.conn, "/papers/#{ctx.slug}")
    render_click(fresh, "paper-toggle-edit", %{})
    assert has_element?(fresh, ".bp-paper-editor")
  end

  test "D: Studio offers the readable stream without the editor", ctx do
    without_settings(ctx.paper)
    {:ok, view, _} = live(ctx.conn, scoped_studio("/d/#{@dataset}/studio/paper/#{ctx.slug}"))
    assert has_element?(view, "[data-paper-read-only]", RefusedOps.notice())
    assert has_element?(view, "#paper-body-#{ctx.slug}", "Red apple")
    refute has_element?(view, ".bp-paper-editor")
    refute has_element?(view, "[data-test-id=paper-edit-toggle]")
  end

  for surface <- [:reader, :studio] do
    test "E: #{surface} names the refusal and preserves the last save", ctx do
      path =
        case unquote(surface) do
          :reader -> "/papers/#{ctx.slug}"
          :studio -> scoped_studio("/d/#{@dataset}/studio/paper/#{ctx.slug}")
        end

      {:ok, view, _} = live(ctx.conn, path)
      if unquote(surface) == :reader, do: render_click(view, "paper-toggle-edit", %{})
      assert %{saved: true, rev: next} = save(view, "Green apple", rev(view))
      first = Repo.get!(Document, ctx.paper.id)
      assert Jason.encode!(first.content["blocks"]) =~ "Green apple"
      without_settings(first)

      assert %{saved: false, rejected: "paper_schema_missing", reason: @warning} =
               save(view, "Golden pear", next)

      assert Repo.get!(Document, first.id) == first
    end
  end

  test "F: ordinary saves, stale revisions and unknown errors stay distinct", ctx do
    {:ok, view, _} = live(ctx.conn, "/papers/#{ctx.slug}")
    render_click(view, "paper-toggle-edit", %{})
    old = rev(view)
    assert %{saved: true} = save(view, "Green apple", old)
    assert %{saved: false, conflict: true} = stale = save(view, "Yellow apple", old)
    refute stale[:rejected] == "paper_schema_missing"
    assert RefusedOps.rejection({:view_refused, %{code: "precondition_failed"}}, ctx.paper) == %{}
    without_settings(ctx.paper)
    assert RefusedOps.rejection(:unknown, ctx.paper) == %{}
    assert RefusedOps.rejection(:precondition_failed, ctx.paper) == %{}
  end

  test "G: an open or returning Studio editor stays, a fresh one is read only", ctx do
    {:ok, view, _} = live(ctx.conn, scoped_studio("/d/#{@dataset}/studio/paper/#{ctx.slug}"))
    assert has_element?(view, ".bp-paper-editor")
    open = :sys.get_state(view.pid).socket
    without_settings(ctx.paper)

    missing? = fn assigns ->
      socket = Phoenix.Component.assign(open, assigns)
      SharedPaper.setup_paper_view(socket, open.assigns.paper_doc).assigns.paper_schema_missing
    end

    fresh = %{paper_doc: nil, paper_schema_missing: false, paper_refused_key: nil}
    key = "#{@dataset}:paper:#{open.assigns.paper_doc.doc_id}"
    unsent = %{attempted?: true, malformed?: false, pending?: true, key: key, tokens: []}

    # The same paper is set up again while its editor is open.
    refute missing?.(%{})
    # A page connects again with unsent words, or after a refusal.
    refute missing?.(Map.put(fresh, :paper_canvas_resume_attempt, unsent))
    refute missing?.(%{fresh | paper_refused_key: key})
    # Nothing to protect here: a fresh load, or a hint for another paper.
    assert missing?.(fresh)
    assert missing?.(Map.put(fresh, :paper_canvas_resume_attempt, %{unsent | key: key <> "x"}))
    assert missing?.(%{fresh | paper_refused_key: key <> "x"})

    # A real reconnect on the ordinary link finds the paper without its desk row.
    returning = put_connect_params(ctx.conn, %{"paper_refused_key" => key})
    path = scoped_studio("/d/#{@dataset}/studio/paper/#{ctx.slug}")
    {:ok, back, _} = live(returning, path)
    assert has_element?(back, ".bp-paper-editor")
  end

  test "H: a failed settings lookup is never reported as missing settings", ctx do
    refusal = {:view_refused, %{code: "scope_unresolved"}}

    # Rolled back with ConnCase's SQL sandbox.
    Repo.query!("ALTER TABLE schema_definitions RENAME TO schema_definitions_away")

    assert_raise Postgrex.Error, fn -> Papers.reader_schema(ctx.paper, "paper", @dataset) end
    refute RefusedOps.missing?(ctx.paper)
    assert RefusedOps.rejection(refusal, ctx.paper) == %{}

    Repo.query!("ALTER TABLE schema_definitions_away RENAME TO schema_definitions")
    without_settings(ctx.paper)
    assert %{rejected: "paper_schema_missing"} = RefusedOps.rejection(refusal, ctx.paper)
  end
end
