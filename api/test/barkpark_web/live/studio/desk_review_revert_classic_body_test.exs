defmodule BarkparkWeb.Studio.DeskReviewRevertClassicBodyTest do
  @moduledoc """
  Review changes' Revert on a classic body: a rich-text field stored as
  `{blocks, html}` (the classic editor's shape), not as a bare block list.
  Revert writes the published body back into the draft (the stored row read
  back), and the field leaves the list (#26990).
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy
  alias BarkparkWeb.EditorPost
  alias BarkparkWeb.Studio.Desk.FieldDiff
  alias BarkparkWeb.Studio.StudioLive.PostIdentity

  @dataset "production"
  @review ",changesInspectorTab=review,inspect=sanity%2Fstructure%2Fhistory"
  @panel ~s([data-pane-editing] aside[aria-label="History"] [role="tabpanel"])

  setup %{conn: conn} = context do
    n = System.unique_integer([:positive])
    type = "rvc_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Classic #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "body", "title" => "Body", "type" => "richText"}
          ]
        },
        @dataset
      )

    para = fn id, text ->
      %{"id" => id, "type" => "paragraph", "content" => [%{"type" => "text", "value" => text}]}
    end

    body = fn blocks ->
      %{
        "blocks" => blocks,
        "html" => Barkpark.PortableDoc.Render.render_blocks(blocks, %{style: :article})
      }
    end

    published =
      Map.get_lazy(context, :published, fn ->
        body.([para.("p1", "First paragraph."), para.("p2", "Second paragraph.")])
      end)

    draft = body.([para.("p1", "First paragraph, edited."), para.("p2", "Second paragraph.")])

    id = "rvc-#{n}"

    # `published: :none` publishes a document with no body at all.
    content = if published == :none, do: %{}, else: %{"body" => published}

    {:ok, _} =
      Content.create_document(
        type,
        %{"doc_id" => id, "title" => "Classic post", "content" => content},
        @dataset
      )

    {:ok, _} = Content.publish_document(id, type, @dataset)

    {:ok, _} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => Content.draft_id(id),
          "title" => "Classic post",
          "content" => %{"body" => draft}
        },
        @dataset
      )

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "desk-review-classic-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id

    {:ok, _} =
      Auth.create_token(raw, "desk-review-classic", @dataset, ~w(read write admin), ws_id)

    root = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
     type: type,
     id: id,
     published_body: published,
     url: "#{root}/#{type};#{id}"}
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  defp stored(c, id) do
    {:ok, doc} = Content.get_document(id, c.type, @dataset)
    doc.content
  end

  defp expected_body(:none), do: nil
  defp expected_body(published), do: published

  defp mark(view), do: Map.take(EditorPost.marks(view), [PostIdentity.key()])

  test "Revert on a classic body {blocks, html} restores the published body", c do
    {:ok, view, _} = live(c.conn, c.url <> @review)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)
    assert has_element?(view, ~s(#{@panel} li[data-field="body"]))

    render_hook(view, "desk-field-revert", Map.merge(mark(view), %{"field" => "body"}))

    body = stored(c, Content.draft_id(c.id))["body"]
    assert body == c.published_body, "draft body is #{inspect(body)}"
    assert stored(c, c.id)["body"] == c.published_body

    refute has_element?(view, ~s(#{@panel} li[data-field="body"]))
    assert has_element?(view, @panel, "There are no changes")
  end

  # Revert to a published body with no blocks clears the draft's blocks: an
  # empty body is not "nothing to write" (R1 on #37143).
  for {label, published} <- [
        {"an empty {blocks, html}", %{"blocks" => [], "html" => ""}},
        {"an empty block list", []},
        {"no body", :none},
        {"plain HTML", "<p>Published words.</p>"}
      ] do
    @tag published: published
    test "Revert to #{label} clears a populated {blocks, html} draft", c do
      {:ok, view, _} = live(c.conn, c.url <> @review)
      render_async(view, 5_000)
      assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)
      assert has_element?(view, ~s(#{@panel} li[data-field="body"]))

      render_hook(view, "desk-field-revert", Map.merge(mark(view), %{"field" => "body"}))

      body = stored(c, Content.draft_id(c.id))["body"]
      expected = expected_body(c.published_body)

      refute match?(%{"blocks" => [_ | _]}, body), "draft kept its blocks: #{inspect(body)}"
      assert FieldDiff.same?(body, expected), "draft body is #{inspect(body)}"

      refute has_element?(view, ~s(#{@panel} li[data-field="body"]))
      assert has_element?(view, @panel, "There are no changes")
    end
  end
end
