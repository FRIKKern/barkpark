defmodule BarkparkWeb.Studio.DeskReviewRedactionTest do
  @moduledoc """
  task-a22c68296c66f720 — the desk's Review changes tab draws its diff
  through the viewer clamp (`ViewerClamp`), as the editor, the published
  view and an old revision do: a socket the write tier denies does not see
  a `private` field's values there.

  The diff reads two kinds of stored version raw: the published version
  (for a draft, cached per draft in `desk_published`) and old revisions
  (for a published document, between its last two publishes). The viewer
  is an admin whose seat is cut to a read-only role while the desk is open
  (`/_desk` admits only admins at mount).
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Accounts
  alias Barkpark.Content
  alias Barkpark.Repo
  alias Barkpark.Tenancy
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias Barkpark.Tenancy.{Membership, Role, RolePermission}

  @dataset "production"
  # One word each, so the diff's word split cannot hide a match.
  @first "Firstsecretword"
  @second "Secondsecretword"
  # The public field's change, as the diff draws it.
  @public ~s(<ins title="Added by API token">New</ins>)
  @review ",changesInspectorTab=review,inspect=sanity%2Fstructure%2Fhistory"
  @history ",changesInspectorTab=history,inspect=sanity%2Fstructure%2Fhistory"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "drr-#{n}", name: "Review redaction #{n}"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "default", name: "Default"})
    scope = [workspace_id: ws.id, project_id: proj.id]

    # A read-only custom role: no built-in role lacks `write`.
    {:ok, role} = Repo.insert(Role.changeset(%Role{}, %{name: "reader", workspace_id: ws.id}))

    {:ok, _} =
      Repo.insert(
        RolePermission.changeset(%RolePermission{}, %{role_id: role.id, action: "read"})
      )

    {:ok, user} =
      Accounts.register_user(%{email: "drr-#{n}@example.com", password: "correct-horse-battery"})

    {:ok, seat} = TenancyAuth.create_membership(ws.id, user.id, "admin", "user")
    {:ok, raw} = Accounts.create_user_session_token(user)

    type = "drr_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Review redaction #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "bio", "title" => "Bio", "type" => "string"},
            %{"name" => "email", "title" => "Email", "type" => "string", "private" => true}
          ]
        },
        @dataset,
        scope
      )

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"user_session" => raw}),
     seat: seat,
     scope: scope,
     type: type,
     base: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk/#{type};"}
  end

  # Published with `@first`, then a draft over it with `@second`; with
  # `publish_again?` the draft is published too (two publishes, no draft).
  defp document!(c, id, publish_again?) do
    {:ok, _} =
      Content.create_document(
        c.type,
        %{"doc_id" => id, "title" => "Ada", "bio" => "Old bio", "email" => @first},
        @dataset,
        c.scope
      )

    {:ok, _} = Content.publish_document(id, c.type, @dataset, c.scope)

    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{
          "doc_id" => Content.draft_id(id),
          "title" => "Ada",
          "bio" => "New bio",
          "email" => @second
        },
        @dataset,
        c.scope
      )

    if publish_again?, do: {:ok, _} = Content.publish_document(id, c.type, @dataset, c.scope)
    c.base <> id
  end

  defp open(c, path) do
    {:ok, view, _} = live(c.conn, path)
    render_async(view, 5_000)
    view
  end

  defp demote!(c) do
    {:ok, _} = c.seat |> Ecto.Changeset.change(role: "reader") |> Repo.update()
    assert %Membership{role: "reader"} = Repo.get!(Membership, c.seat.id)
  end

  # The tab read again: away to History and back.
  defp reopen(view, at) do
    render_patch(view, at <> @history)
    render_patch(view, at <> @review)
    render_async(view, 5_000)
    view |> element("[data-desk-review]") |> render()
  end

  for {label, again?} <- [
        {"a draft against the published version", false},
        {"the last two publishes", true}
      ] do
    test "Review changes of #{label}: a read-only viewer sees no private value", c do
      at = document!(c, "drr-#{unquote(again?)}", unquote(again?))
      view = open(c, at <> @review)

      # CONTROL first: the admin's diff carries the private values.
      admin = view |> element("[data-desk-review]") |> render()
      assert admin =~ @public
      assert admin =~ @first

      demote!(c)
      html = reopen(view, at)

      assert html =~ @public
      refute html =~ @first
      refute html =~ @second
    end
  end

  test "CONTROL: an admin's diff read again keeps the private values", c do
    at = document!(c, "drr-admin", false)
    view = open(c, at <> @review)

    html = reopen(view, at)
    assert html =~ @public
    assert html =~ @first
  end
end
