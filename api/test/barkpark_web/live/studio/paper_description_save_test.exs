defmodule BarkparkWeb.Studio.PaperDescriptionSaveTest do
  @moduledoc """
  Saving a paper's description or a label changes that field alone: the rest of the paper is the
  same afterwards.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Barkpark.TenancyFixtures

  alias Barkpark.{Accounts, Content}

  @dataset "production"
  @kept ~w(event_type season style blocks)

  setup %{conn: conn} do
    ws = create_workspace!("description-save-#{System.unique_integer([:positive])}")
    proj = create_project!(ws, "description-save-proj")
    {:ok, _} = Barkpark.Tenancy.get_or_create_dataset(proj, @dataset)
    scope = [workspace_id: ws.id, project_id: proj.id]

    fields =
      for name <- ~w(title description event_type season style),
          do: %{"name" => name, "title" => String.capitalize(name), "type" => "string"}

    paper = %{
      "name" => "paper",
      "title" => "Papers",
      "visibility" => "public",
      "fields" => fields
    }

    {:ok, _} = Content.upsert_schema(paper, @dataset, scope)
    Barkpark.LabelFixtures.register_tags!(@dataset, ["harbour-winter"])

    words = [%{"type" => "text", "value" => "The ice came early that year."}]

    content = %{
      "description" => "The first description.",
      "event_type" => "history",
      "season" => "winter",
      "style" => "article",
      "blocks" => [
        %{"id" => "h", "type" => "heading", "level" => 1, "text" => "The harbour in winter"},
        %{"id" => "p", "type" => "paragraph", "content" => words}
      ]
    }

    attrs = %{"_id" => "harbour", "title" => "The harbour in winter", "content" => content}
    {:ok, _} = Content.create_document("paper", attrs, @dataset, scope)

    email = "description-save-#{System.unique_integer([:positive])}@example.com"
    {:ok, user} = Accounts.register_user(%{email: email, password: "correct-horse-battery"})
    {:ok, _} = Barkpark.Tenancy.Auth.create_membership(ws.id, user.id, "member", "user")
    {:ok, raw} = Accounts.create_user_session_token(user)
    conn = Plug.Test.init_test_session(conn, %{"user_session" => raw})

    path = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/paper/harbour"
    {:ok, view, _} = live(conn, path)
    %{view: view, scope: scope}
  end

  defp stored(scope) do
    {:ok, paper} = Content.get_document("drafts.harbour", "paper", @dataset, scope)
    paper
  end

  test "the rest of the paper is the same after each save", %{view: view, scope: scope} do
    before = stored(scope)
    for field <- @kept, do: assert(before.content[field], "CONTROL: #{field} is not stored")

    view
    |> element(~s(form[phx-change="sidebar-description-change"]))
    |> render_change(%{"value" => "What the harbour looked like that winter."})

    described = stored(scope)
    assert described.content["description"] == "What the harbour looked like that winter."
    assert described.title == before.title
    assert Map.take(described.content, @kept) == Map.take(before.content, @kept)

    view
    |> element(~s(form[data-test-id="sidebar-label-add"]))
    |> render_submit(%{
      "tag" => "harbour-winter",
      "strength" => "80",
      "rationale" => "The paper is about the harbour in winter."
    })

    labelled = stored(scope)
    assert [%{"tag" => "harbour-winter"}] = labelled.content["tags"]
    assert labelled.title == before.title
    kept = ["description" | @kept]
    assert Map.take(labelled.content, kept) == Map.take(described.content, kept)
  end
end
