defmodule BarkparkWeb.Studio.DeskViewRedactionTest do
  @moduledoc """
  The desk's published view (`?perspective=published`, `PublishedView`) and
  an old revision (`rev=`, `RevisionView`) draw the document through the
  same viewer clamp as the Studio's editor form (`ViewerClamp`): a socket
  the write tier denies sees a `private` field redacted.

  `/_desk` admits only workspace admins at mount, so the viewer here is one
  the desk already holds: an admin whose seat is cut to a read-only role
  while the desk is open. Both views read again after that (the published
  one on the desk's refresh, a revision on the URL that names it). Before
  the clamp they built the form from the raw stored version, so the
  private value was drawn for that viewer.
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
  @secret "ada-private@example.invalid"
  @public "Visible biography text"
  @history ",changesInspectorTab=history,inspect=sanity%2Fstructure%2Fhistory"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "dvr-#{n}", name: "Desk redaction #{n}"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "default", name: "Default"})
    scope = [workspace_id: ws.id, project_id: proj.id]

    # A read-only custom role: no built-in role lacks `write`.
    {:ok, role} = Repo.insert(Role.changeset(%Role{}, %{name: "reader", workspace_id: ws.id}))

    {:ok, _} =
      Repo.insert(
        RolePermission.changeset(%RolePermission{}, %{role_id: role.id, action: "read"})
      )

    {:ok, user} =
      Accounts.register_user(%{email: "dvr-#{n}@example.com", password: "correct-horse-battery"})

    {:ok, seat} = TenancyAuth.create_membership(ws.id, user.id, "admin", "user")
    {:ok, raw} = Accounts.create_user_session_token(user)

    type = "dvr_#{n}"
    id = "dvr-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Redaction #{n}",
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

    published = %{"title" => "Ada", "bio" => @public, "email" => @secret}

    {:ok, _} =
      Content.create_document(type, Map.put(published, "doc_id", id), @dataset, scope)

    {:ok, _} = Content.publish_document(id, type, @dataset, scope)

    # A draft over it, so the published view and the revision are not the
    # editor's own document.
    draft = %{
      "title" => "Ada draft",
      "bio" => "Draft biography",
      "email" => "draft@example.invalid"
    }

    {:ok, _} =
      Content.upsert_document(
        type,
        Map.put(draft, "doc_id", Content.draft_id(id)),
        @dataset,
        scope
      )

    rev =
      id
      |> Content.list_revisions(type, @dataset, [limit: 10] ++ scope)
      |> Enum.find(&(&1.action == "publish"))

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"user_session" => raw}),
     seat: seat,
     rev: rev.id,
     at: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk/#{type};#{id}"}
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

  defp shown(view, form) do
    view |> element("[data-pane-editing] fieldset[#{form}]") |> render()
  end

  test "the published view draws a private field redacted for a read-only viewer", c do
    view = open(c, c.at <> "?perspective=published")

    # CONTROL: an admin sees every field of the published version.
    assert shown(view, "data-desk-published-form") =~ @secret

    demote!(c)
    send(view.pid, :desk_refresh)
    render_async(view, 5_000)

    html = shown(view, "data-desk-published-form")
    assert html =~ @public
    refute html =~ @secret
  end

  test "an old revision draws a private field redacted for a read-only viewer", c do
    view = open(c, c.at <> @history)
    demote!(c)

    render_patch(view, c.at <> @history <> ",rev=#{c.rev}")
    render_async(view, 5_000)

    html = shown(view, "data-desk-revision-form")
    assert html =~ @public
    refute html =~ @secret
  end

  test "CONTROL: an admin's revision keeps the private field", c do
    view = open(c, c.at <> @history <> ",rev=#{c.rev}")

    html = shown(view, "data-desk-revision-form")
    assert html =~ @public
    assert html =~ @secret
  end
end
