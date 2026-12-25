defmodule BarkparkWeb.Studio.StudioCreateProjectSeatTest do
  @moduledoc """
  A new project is made only by a principal with a write seat in the workspace.
  Studio's own handler asks for the seat, as `StudioChrome` and REST do.

  Every refused grant holder first saves a document in the same page. A refusal
  there is then about the project, never about a sign-in that writes nothing.

  Studio (StudioLive) and the pages the chrome answers (Media) refuse in the
  same three sentences: no write seat, a key that only reads in front of an
  account that writes, and a key that stopped working while the page was open.
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.AccessFixtures, only: [bind_grant!: 3]
  import Barkpark.TenancyFixtures
  import Phoenix.LiveViewTest

  alias Barkpark.{Accounts, Auth, Content, Repo, Tenancy}
  alias Barkpark.Tenancy.{Role, RolePermission}
  alias BarkparkWeb.EditorPost

  @ds "production"
  @type_name "cpseatnote"

  @no_seat "You need write access in this workspace to create a project — ask an owner to add you"
  @read_key "You are signed in with a key that can only read. " <>
              "Sign out, then sign in with your account to create a project"
  @dead_key "Your access key no longer works. Sign in again to create a project"

  @no_seat_nb "Du trenger skrivetilgang i dette arbeidsområdet for å opprette et prosjekt " <>
                "— be en eier om å legge deg til"
  @read_key_nb "Du er logget inn med en nøkkel som bare kan lese. " <>
                 "Logg ut, og logg så inn med kontoen din for å opprette et prosjekt"
  @dead_key_nb "Tilgangsnøkkelen din virker ikke lenger. " <>
                 "Logg inn på nytt for å opprette et prosjekt"

  # "" is Studio itself (StudioLive); "/media" is a page the chrome answers.
  @pages [{"Studio", ""}, {"a chrome page", "/media"}]

  # A workspace of its own, so the seat is what decides.
  setup do
    ws = create_workspace!("cpseat-#{System.unique_integer([:positive])}")
    {:ok, proj} = Tenancy.create_project_with_dataset(ws, %{name: "cpseat-p"})
    seed(ws, proj)
  end

  defp seed(ws, proj) do
    scope = [workspace_id: ws.id, project_id: proj.id]
    id = "cpseat-#{System.unique_integer([:positive])}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Seat note",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @ds,
        scope
      )

    {:ok, _} =
      Content.create_document(@type_name, %{"doc_id" => id, "title" => "Before"}, @ds, scope)

    %{ws: ws, proj: proj, scope: scope, doc: id}
  end

  # ── who is asking ───────────────────────────────────────────────────────────

  defp account! do
    email = "cpseat-#{System.unique_integer([:positive])}@example.com"
    {:ok, user} = Accounts.register_user(%{email: email, password: "correct-horse-battery"})
    {:ok, raw} = Accounts.create_user_session_token(user)
    {user, %{"user_session" => raw}}
  end

  defp seated!(ws, role) do
    {user, session} = account!()
    {:ok, _} = Tenancy.Auth.create_membership(ws.id, user.id, role, "user")
    {user, session}
  end

  # A seat whose custom role grants `read` and nothing else.
  defp reader!(ws) do
    name = "cpseat-reader-#{System.unique_integer([:positive])}"
    {:ok, role} = Repo.insert(Role.changeset(%Role{}, %{name: name, workspace_id: ws.id}))

    {:ok, _} =
      Repo.insert(
        RolePermission.changeset(%RolePermission{}, %{role_id: role.id, action: "read"})
      )

    seated!(ws, name)
  end

  defp key!(ws, permissions) do
    raw = "cpseat-" <> Ecto.UUID.generate()
    {:ok, token} = Auth.create_token(raw, "cpseat", @ds, permissions, ws.id)
    {token, %{"api_token" => raw}}
  end

  defp grant_write!(c, user, width) do
    scope =
      case width do
        :dataset -> %{project_id: c.proj.id, dataset: @ds}
        :project -> %{project_id: c.proj.id}
        :workspace -> %{}
      end

    bind_grant!(c.ws, user, Map.put(scope, :capabilities, ["read", "write"]))
  end

  # ── what they do ────────────────────────────────────────────────────────────

  defp open(session, c, path) do
    {:ok, view, _html} =
      scoped_conn()
      |> Plug.Test.init_test_session(session)
      |> live("/w/#{c.ws.slug}/p/#{c.proj.slug}/d/#{@ds}/studio" <> path)

    view
  end

  defp open_doc(session, c), do: open(session, c, "/#{@type_name}/#{c.doc}")

  defp save_doc!(view, c) do
    EditorPost.change(view, %{"doc" => %{"title" => "After"}})
    render_click(view, "save")

    assert {:ok, %{title: "After"}} =
             Content.get_document("drafts." <> c.doc, @type_name, @ds, c.scope)
  end

  defp name, do: "cpseat-new-#{System.unique_integer([:positive])}"
  defp project?(ws, name), do: Enum.any?(Tenancy.list_projects(ws.id), &(&1.name == name))

  defp assert_refused(view, c, sentence) do
    n = name()
    html = render_submit(view, "create-project", %{"name" => n})

    refute project?(c.ws, n), "a project was created without a write seat"
    assert html =~ sentence
  end

  defp assert_creates(view, c) do
    n = name()
    _ = render_submit(view, "create-project", %{"name" => n})
    assert project?(c.ws, n)
  end

  # ── a write grant is not a seat ─────────────────────────────────────────────

  describe "a read seat with a write grant" do
    for width <- [:dataset, :project, :workspace] do
      test "for the whole #{width} saves a document and creates no project", c do
        {user, session} = reader!(c.ws)
        grant_write!(c, user, unquote(width))
        view = open_doc(session, c)

        save_doc!(view, c)
        assert_refused(view, c, @no_seat)
      end
    end
  end

  describe "an account with no seat" do
    test "and a write grant for the whole workspace saves a document and creates no project",
         c do
      {user, session} = account!()
      grant_write!(c, user, :workspace)
      view = open_doc(session, c)

      save_doc!(view, c)
      assert_refused(view, c, @no_seat)
    end

    test "and a write grant for the dataset creates no project in Default" do
      {ws, proj} = ensure_default_scope!()
      c = seed(ws, proj)
      {user, session} = account!()
      grant_write!(c, user, :dataset)
      view = open_doc(session, c)

      save_doc!(view, c)
      assert_refused(view, c, @no_seat)
    end

    test "control: a dataset grant keeps its own scope", c do
      {user, session} = account!()
      grant_write!(c, user, :dataset)
      view = open_doc(session, c)

      save_doc!(view, c)
      assert_refused(view, c, "outside your access grant")
    end
  end

  # ── a key in front of an account ────────────────────────────────────────────

  describe "a key in front of an account with a write seat" do
    for {label, path} <- @pages do
      test "that only reads is told to sign in with the account, on #{label}", c do
        {_token, key} = key!(c.ws, ["read"])
        {_user, session} = seated!(c.ws, "member")
        view = open(Map.merge(key, session), c, unquote(path))

        assert_refused(view, c, @read_key)
        refute render(view) =~ @no_seat
      end

      test "that expires under the open page is told so, on #{label}", c do
        {token, key} = key!(c.ws, ["read", "write"])
        {_user, session} = seated!(c.ws, "member")
        view = open(Map.merge(key, session), c, unquote(path))
        expire!(token)

        assert_refused(view, c, @dead_key)
      end

      test "a Norwegian workspace reads all three refusals in Norwegian, on #{label}", c do
        {:ok, _} = Tenancy.set_workspace_locale(c.ws, "nb-NO")

        {user, session} = reader!(c.ws)
        grant_write!(c, user, :dataset)
        assert_refused(open(session, c, unquote(path)), c, @no_seat_nb)

        {_user, session} = seated!(c.ws, "member")
        {_token, key} = key!(c.ws, ["read"])
        assert_refused(open(Map.merge(key, session), c, unquote(path)), c, @read_key_nb)

        {token, key} = key!(c.ws, ["read", "write"])
        view = open(Map.merge(key, session), c, unquote(path))
        expire!(token)
        assert_refused(view, c, @dead_key_nb)
      end
    end
  end

  defp expire!(token) do
    past = DateTime.utc_now() |> DateTime.add(-60) |> DateTime.truncate(:second)
    token |> Ecto.Changeset.change(expires_at: past) |> Repo.update!()
  end

  # ── a write seat still creates ──────────────────────────────────────────────

  describe "control: a write seat creates a project in Studio" do
    for role <- ["member", "contributor"] do
      test "an account seated as #{role}", c do
        {_user, session} = seated!(c.ws, unquote(role))
        assert_creates(open(session, c, ""), c)
      end
    end

    test "a write key with a seat", c do
      {_token, key} = key!(c.ws, ["read", "write"])
      assert_creates(open(key, c, ""), c)
    end
  end
end
