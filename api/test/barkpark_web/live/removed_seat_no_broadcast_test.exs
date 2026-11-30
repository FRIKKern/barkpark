defmodule BarkparkWeb.Live.RemovedSeatNoBroadcastTest do
  @moduledoc """
  task-37f642733136b783: a seat that goes without the seats broadcast stops
  reading on the next click.

  `LiveScope` re-checked a seat at mount, on a scope-changing patch, and on
  the workspace's seats topic (`Tenancy.Members.announce_seats_changed/1`).
  A desk or Studio click inside the same scope was not re-checked, so a seat
  deleted without the broadcast (a lost PubSub message across nodes, a
  repair script, raw SQL) kept reading on every next click until the
  browser reconnected. Here the seat goes with `Repo.delete_all`: no
  broadcast. The next same-scope click is sent to /login and draws no
  document. A still-seated member's click costs one membership query.
  """
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest
  import Barkpark.TenancyFixtures

  alias Barkpark.{Accounts, Auth, Content, Repo, Tenancy}

  @one "NOCAST-DOC-ONE"
  @two "NOCAST-DOC-TWO"

  setup %{conn: conn} do
    ws = create_workspace!("seat-nocast-#{System.unique_integer([:positive])}")
    proj = create_project!(ws, "default")
    {:ok, _} = Tenancy.get_or_create_dataset(proj, "production")

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "post",
          "title" => "Posts",
          "visibility" => "private",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        "production",
        workspace_id: ws.id,
        project_id: proj.id
      )

    {:ok, one} = create_document_in!(ws, proj, "post", %{"title" => @one}, "production")
    {:ok, two} = create_document_in!(ws, proj, "post", %{"title" => @two}, "production")

    {:ok,
     conn: conn, ws: ws, one: one, two: two, root: "/w/#{ws.slug}/p/default/d/production/studio"}
  end

  # A token seated in `ws` as admin.
  defp seated(ctx, :api_token) do
    raw = "seat-nocast-" <> Ecto.UUID.generate()

    {:ok, tok} =
      Auth.create_token(raw, "seat-nocast", "production", ["read", "write", "admin"], ctx.ws.id)

    {1, _} =
      Repo.update_all(
        from(m in Tenancy.Membership,
          where: m.principal_id == ^tok.id and m.principal_type == "api_token"
        ),
        set: [role: "admin"]
      )

    {Plug.Test.init_test_session(ctx.conn, %{"api_token" => raw}), tok.id}
  end

  defp seated(ctx, :user) do
    email = "seat-nocast-#{System.unique_integer([:positive])}@example.com"
    {:ok, user} = Accounts.register_user(%{email: email, password: "correct-horse-battery"})
    {:ok, _} = Tenancy.Auth.create_membership(ctx.ws.id, user.id, "admin", "user")
    {:ok, raw} = Accounts.create_user_session_token(user)
    {Plug.Test.init_test_session(ctx.conn, %{"user_session" => raw}), user.id}
  end

  defp doc_path(ctx, :desk, doc), do: "#{ctx.root}/_desk/post;#{pub(doc)}"
  defp doc_path(ctx, :studio, doc), do: "#{ctx.root}/post/#{pub(doc)}"

  defp pub(doc), do: String.replace_prefix(doc.doc_id, "drafts.", "")

  # The seat goes with no seats broadcast.
  defp unseat_quietly(ctx, principal_id) do
    {1, _} =
      Repo.delete_all(
        from(m in Tenancy.Membership,
          where: m.workspace_id == ^ctx.ws.id and m.principal_id == ^principal_id
        )
      )
  end

  # The tables LiveScope's own queries read while `fun` runs, and how many
  # membership queries ran in all. The telemetry handler runs in the querying
  # process, so its stack names the caller.
  defp scope_queries(fun) do
    me = self()
    id = {__MODULE__, make_ref()}

    :telemetry.attach(
      id,
      [:barkpark, :repo, :query],
      fn _, _, meta, _ ->
        {:current_stacktrace, stack} = Process.info(self(), :current_stacktrace)
        scope? = Enum.any?(stack, &(elem(&1, 0) == BarkparkWeb.LiveScope))
        send(me, {:nocast_query, meta[:source], scope?})
      end,
      nil
    )

    try do
      fun.()
    after
      :telemetry.detach(id)
    end

    count({[], 0})
  end

  defp count({scope, members}) do
    receive do
      {:nocast_query, source, scope?} ->
        count({
          if(scope?, do: [source | scope], else: scope),
          members + if(source == "workspace_memberships", do: 1, else: 0)
        })
    after
      0 -> {Enum.reverse(scope), members}
    end
  end

  for surface <- [:desk, :studio], principal <- [:api_token, :user] do
    @surface surface
    @principal principal

    test "#{surface} #{principal}: a seat deleted with no broadcast is refused on the next click",
         ctx do
      {conn, id} = seated(ctx, @principal)
      {:ok, view, _html} = live(conn, doc_path(ctx, @surface, ctx.one))
      assert render_async(view, 5_000) =~ @one, "the page did not show the document: no test"

      unseat_quietly(ctx, id)

      assert {:error, {:redirect, %{to: "/login"}}} =
               render_patch(view, doc_path(ctx, @surface, ctx.two))

      refute Process.alive?(view.pid)
    end

    test "#{surface} #{principal}: control: a seated member's click reads; the re-check is one query",
         ctx do
      {conn, _id} = seated(ctx, @principal)
      {:ok, view, _html} = live(conn, doc_path(ctx, @surface, ctx.one))
      render_async(view, 5_000)

      {scope, members} =
        scope_queries(fn ->
          render_patch(view, doc_path(ctx, @surface, ctx.two))
          render_async(view, 5_000)
        end)

      assert render(view) =~ @two

      assert scope == ["workspace_memberships"],
             "LiveScope's queries for the click: #{inspect(scope)} (#{members} membership queries in all)"
    end

    test "#{surface} #{principal}: the mount checks the seat once, as before", ctx do
      {conn, _id} = seated(ctx, @principal)

      {scope, _members} =
        scope_queries(fn ->
          {:ok, view, _html} = live(conn, doc_path(ctx, @surface, ctx.one))
          render_async(view, 5_000)
        end)

      # The page load and the socket's mount: each resolves the scope once.
      assert Enum.frequencies(scope)["workspace_memberships"] == 2,
             "LiveScope's queries for the mount: #{inspect(scope)}"
    end
  end
end
