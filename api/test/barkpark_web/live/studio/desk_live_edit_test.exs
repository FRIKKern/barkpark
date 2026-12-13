defmodule BarkparkWeb.Studio.DeskLiveEditTest do
  @moduledoc """
  gh-27014: the Desk's writes to a `liveEdit` type land on the published
  document, under every publish gate, and leave no draft behind (a draft
  would make the next API write answer 409 `draft_twin_exists`).
  `Content.LiveEdit.write/4`.
  """
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest

  alias Barkpark.Accounts
  alias Barkpark.Content
  alias Barkpark.Tenancy
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias BarkparkWeb.EditorPost

  @dataset "production"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "dle-#{n}", name: "Desk live edit #{n}"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "default", name: "Default"})
    scope = [workspace_id: ws.id, project_id: proj.id]
    type = "dle_#{n}"
    id = "dle-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Live #{n}",
          "visibility" => "public",
          "liveEdit" => true,
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "bio", "title" => "Bio", "type" => "string"}
          ]
        },
        @dataset,
        scope
      )

    {:ok, _} =
      Content.apply_mutations(
        [
          %{
            "createOrReplace" => %{
              "_id" => id,
              "_type" => type,
              "title" => "Ada",
              "content" => %{"bio" => "Published biography"}
            }
          }
        ],
        @dataset,
        scope
      )

    studio = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio"

    {:ok,
     conn: conn,
     ws: ws,
     n: n,
     scope: scope,
     type: type,
     id: id,
     studio: studio,
     at: "#{studio}/_desk/#{type};#{id}"}
  end

  defp sign_in(c, role) do
    email = "dle-#{role}-#{c.n}-#{System.unique_integer([:positive])}@example.com"
    {:ok, user} = Accounts.register_user(%{email: email, password: "correct-horse-battery"})
    {:ok, _} = TenancyAuth.create_membership(c.ws.id, user.id, role, "user")
    {:ok, raw} = Accounts.create_user_session_token(user)
    Plug.Test.init_test_session(c.conn, %{"user_session" => raw})
  end

  defp open(c, role) do
    {:ok, view, _} = live(sign_in(c, role), c.at)
    render_async(view, 5_000)
    view
  end

  defp row(c, id) do
    case Content.get_document(id, c.type, @dataset, c.scope) do
      {:ok, %{doc_id: ^id} = doc} -> doc
      _ -> nil
    end
  end

  defp autosave(view, doc) do
    render_hook(view, "autosave", Map.merge(EditorPost.marks(view), %{"doc" => doc}))
  end

  test "an autosave publishes the change and leaves no draft", c do
    view = open(c, "admin")
    autosave(view, %{"bio" => "Live biography"})

    assert row(c, c.id).content["bio"] == "Live biography"
    refute row(c, Content.draft_id(c.id))

    # The next API write is not refused by a draft twin.
    assert {:ok, _} =
             Content.apply_mutations(
               [%{"patch" => %{"id" => c.id, "type" => c.type, "set" => %{"bio" => "API"}}}],
               @dataset,
               c.scope
             )

    assert row(c, c.id).content["bio"] == "API"
  end

  test "\"+\" creates a published document, not a draft", c do
    view = open(%{c | at: "#{c.studio}/#{c.type}"}, "admin")
    render_click(view, "new-document", %{"type" => c.type})

    ids =
      Barkpark.Repo.all(
        from d in Barkpark.Content.Document,
          where: d.type == ^c.type and d.doc_id != ^c.id,
          select: d.doc_id
      )

    assert [new_id] = ids
    refute String.starts_with?(new_id, "drafts.")
  end

  test "Duplicate makes a published copy, not a draft", c do
    view = open(c, "admin")
    EditorPost.press(view, "duplicate-doc")

    ids =
      Barkpark.Repo.all(
        from d in Barkpark.Content.Document,
          where: d.type == ^c.type and d.doc_id != ^c.id,
          select: d.doc_id
      )

    assert [copy] = ids
    refute String.starts_with?(copy, "drafts.")
    refute row(c, Content.draft_id(c.id))
  end

  test "Restore puts an old revision back on the published row", c do
    {:ok, _} =
      Content.apply_mutations(
        [%{"patch" => %{"id" => c.id, "type" => c.type, "set" => %{"bio" => "Second"}}}],
        @dataset,
        c.scope
      )

    view = open(c, "admin")
    render_click(view, "show-history", %{})

    first =
      Content.list_revisions(c.id, c.type, @dataset, Keyword.put(c.scope, :limit, 30))
      |> Enum.find(&(&1.content["bio"] == "Published biography"))

    for step <- ~w(ask-restore-revision confirm-restore-revision) do
      EditorPost.press_on(
        view,
        element(view, ~s(button[phx-click="#{step}"][phx-value-id="#{first.id}"]))
      )
    end

    assert row(c, c.id).content["bio"] == "Published biography"
    refute row(c, Content.draft_id(c.id))
  end

  test "a contributor seat may not write a live-edit type from the Desk", c do
    view = open(c, "contributor")
    before = row(c, c.id)

    html = autosave(view, %{"bio" => "Contributor change"})
    assert html =~ "cannot publish"

    assert row(c, c.id).rev == before.rev
    assert row(c, c.id).content["bio"] == "Published biography"
    refute row(c, Content.draft_id(c.id))
  end

  test "a type without liveEdit still autosaves a draft", c do
    {:ok, schema} = Content.resolve_schema(c.type, @dataset, c.scope)

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => c.type,
          "title" => schema.title,
          "visibility" => "public",
          "fields" => schema.fields,
          "liveEdit" => false
        },
        @dataset,
        c.scope
      )

    view = open(c, "admin")
    autosave(view, %{"bio" => "Draft biography"})

    assert row(c, Content.draft_id(c.id)).content["bio"] == "Draft biography"
    assert row(c, c.id).content["bio"] == "Published biography"
  end
end
