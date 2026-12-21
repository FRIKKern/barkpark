defmodule BarkparkWeb.Studio.DeskReviewChangesPaperTest do
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Content, LabelFixtures, Repo, TenancyFixtures}
  alias BarkparkWeb.EditorPost

  @dataset "production"
  @id "desk-review-paper"
  @legacy "Unverified marigold"
  @review ",changesInspectorTab=review,inspect=sanity%2Fstructure%2Fhistory"

  setup %{conn: conn} do
    {ws, project} = TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: project.id]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "paper",
          "title" => "Papers",
          "fields" => [%{"name" => "excerpt", "type" => "string", "title" => "Excerpt"}]
        },
        @dataset,
        scope
      )

    labels = LabelFixtures.with_registered_labels(%{}, @dataset, 3)

    for {title, excerpt} <- [{"Harbor", "Low tide"}, {"Coast", "High tide"}] do
      attrs = %{
        "doc_id" => Content.draft_id(@id),
        "title" => title,
        "content" => Map.put(labels, "excerpt", excerpt)
      }

      {:ok, paper} = Content.upsert_document("paper", attrs, @dataset, scope)

      # Simulate a legacy column-only rename before the first publish.
      if title == "Harbor", do: paper |> Ecto.Changeset.change(title: @legacy) |> Repo.update!()

      {:ok, _} = Content.publish_document(@id, "paper", @dataset, scope)
    end

    # Only the old column disagrees with the title saved in the snapshot.
    [latest, earlier] =
      Content.list_revisions(@id, "paper", @dataset, scope)
      |> Enum.filter(&(&1.action == "publish"))

    assert latest.title == "Coast"
    assert earlier.content["title"] == "Harbor"
    assert earlier.title == @legacy

    raw = Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "Desk reviewer", @dataset, ~w(read write), ws.id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})
    url = scoped_studio("/d/#{@dataset}/studio/_desk/paper;#{@id}#{@review}")
    {:ok, view, _} = live(conn, url)
    render_async(view, 5_000)

    assert has_element?(view, "[data-desk-review] [data-field=title]", "Harbor")
    refute has_element?(view, "[data-desk-review]", @legacy)
    assert has_element?(view, "[data-desk-review] [data-field=excerpt] del", "Low")
    assert {:error, :not_found} = draft(scope)
    %{view: view, scope: scope}
  end

  defp draft(scope), do: Content.get_document(Content.draft_id(@id), "paper", @dataset, scope)

  test "title revert restores the authored title and keeps the current excerpt", ctx do
    assert_revert(ctx, %{"field" => "title"}, "Harbor", "High tide")
  end

  test "excerpt revert keeps the current title", ctx do
    assert_revert(ctx, %{"field" => "excerpt"}, "Coast", "Low tide")
  end

  test "revert all restores both fields without copying the legacy title", ctx do
    assert_revert(ctx, %{"all" => "true"}, "Harbor", "Low tide")
  end

  defp assert_revert(ctx, params, title, excerpt) do
    EditorPost.push(ctx.view, "desk-field-revert", params)
    assert {:ok, saved} = draft(ctx.scope)
    assert saved.title == title
    assert saved.content["title"] == title
    assert saved.content["excerpt"] == excerpt
    refute Jason.encode!(saved.content) =~ @legacy

    assert {:ok, published} = Content.get_document(@id, "paper", @dataset, ctx.scope)
    assert published.title == "Coast"
    assert published.content["excerpt"] == "High tide"
  end
end
