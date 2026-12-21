defmodule BarkparkWeb.TasksScopeStudioTest do
  @moduledoc """
  The `tasks` permission in Studio (gh-36514). A `["read","tasks"]` builder
  token moves tasks through the API and has no Studio use. In Studio the reader
  arm would let it write comments and `readerWrites` types, the same writes
  `TasksScope.clamp/1` refuses on `/v1/data/mutate`. So:

    * `POST /login` refuses it and mints no session;
    * `LiveAuth` and `PaperViewer` refuse a session, legacy cookie or dev token
      that is one, at mount;
    * `Caps` gives it no reader write if a socket carries one anyway.

  Every refusal has a plain `["read"]` token as its control, which does get in
  and does write.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import BarkparkWeb.DeskCommentsFixtures

  alias Barkpark.{Auth, Content, Repo, Tenancy}
  alias Barkpark.Auth.{ApiToken, TokenSession}
  alias BarkparkWeb.{EditorPost, LiveAuth, PaperViewer}
  alias BarkparkWeb.Studio.Caps

  @dataset "production"
  @refusal "builder token"

  setup %{conn: conn} do
    c = desk_setup(conn, "tsstudio")
    comment_schema!()
    ws_id = Tenancy.get_default_workspace().id

    %{c: c, tasks: token!(["read", "tasks"], ws_id), read: token!(["read"], ws_id)}
  end

  describe "POST /login" do
    test "refuses a [read, tasks] token and mints no session", %{conn: conn, tasks: tasks} do
      resp = post(conn, "/login", %{"token" => tasks})

      assert html_response(resp, 403) =~ @refusal
      refute get_session(resp, "api_token_session")
      assert session_rows(tasks) == 0
    end

    test "CONTROL: a [read] token signs in", %{conn: conn, read: read} do
      resp = post(conn, "/login", %{"token" => read})

      assert redirected_to(resp) =~ "/"
      assert is_binary(get_session(resp, "api_token_session"))
      assert session_rows(read) == 1
    end
  end

  describe "a Studio mount" do
    test "refuses a token session minted before /login refused it", %{conn: conn, c: c} = ctx do
      for {label, session} <- [
            {"token session", %{"api_token_session" => session_id!(ctx.tasks)}},
            {"legacy cookie", %{"api_token" => ctx.tasks}}
          ] do
        result = live(Plug.Test.init_test_session(conn, session), c.desk)

        assert match?({:error, {:redirect, %{to: "/login", flash: _}}}, result),
               "#{label}: a tasks token mounted the Desk"

        {:error, {:redirect, %{flash: flash}}} = result
        assert flash["error"] =~ @refusal
      end

      # CONTROL: the same two shapes with a read token mount the Desk.
      for session <- [
            %{"api_token_session" => session_id!(ctx.read)},
            %{"api_token" => ctx.read}
          ] do
        assert {:ok, _view, _html} = live(Plug.Test.init_test_session(conn, session), c.desk)
      end
    end

    test "refuses a dev browser token that is a tasks token", %{conn: conn, c: c, tasks: tasks} do
      previous = Application.get_env(:barkpark, :dev_browser_token)
      Application.put_env(:barkpark, :dev_browser_token, tasks)

      on_exit(fn ->
        if previous,
          do: Application.put_env(:barkpark, :dev_browser_token, previous),
          else: Application.delete_env(:barkpark, :dev_browser_token)
      end)

      assert {:error, {:redirect, %{to: "/login"}}} =
               live(Plug.Test.init_test_session(conn, %{}), c.desk)
    end

    for {mod, hook} <- [{LiveAuth, :fetch_api_token}, {LiveAuth, :admin}, {PaperViewer, :viewer}] do
      test "#{inspect(mod)} :#{hook} halts a tasks token to /login", %{tasks: tasks, read: read} do
        {mod, hook} = {unquote(mod), unquote(hook)}

        assert {:halt, refused} = mod.on_mount(hook, %{}, %{"api_token" => tasks}, bare_socket())
        assert {:redirect, %{to: "/login"}} = refused.redirected
        assert refused.assigns.flash["error"] =~ @refusal

        # CONTROL: a read token is not refused for being a read token.
        refute match?(
                 {:halt, %{assigns: %{flash: %{"error" => "This is a builder" <> _}}}},
                 mod.on_mount(hook, %{}, %{"api_token" => read}, bare_socket())
               )
      end
    end
  end

  describe "a forced Desk mount (LiveAuth bypassed) still writes nothing" do
    test "posting a comment", %{conn: conn, c: c, read: read, tasks: tasks} do
      # CONTROL: a read seat's comment is stored.
      view = desk(%{c | conn: Plug.Test.init_test_session(conn, %{"api_token" => read})})
      send_comment(view, "excerpt", "by read")
      assert eventually(fn -> length(comments_on(c)) == 1 end)

      forced = desk(%{c | conn: Plug.Test.init_test_session(conn, %{"api_token" => read})})
      force_token!(forced, token_struct!(tasks))
      send_comment(forced, "excerpt", "by tasks")

      assert render(forced) =~ ~r/./
      assert length(comments_on(c)) == 1, "a tasks token stored a comment through the Desk"
    end

    test "saving a readerWrites type in the Studio editor",
         %{conn: conn, c: c, read: read, tasks: tasks} do
      # The Desk refuses every reader-arm save (`desk_seat_only?`); the Studio
      # editor is where a read seat saves a readerWrites type.
      reader_writes!(c, %{"patchFields" => ["excerpt"]})
      editor = String.replace(c.desk, "/_desk/#{c.type};#{c.id}", "/#{c.type}/#{c.id}")
      {:ok, view, _} = live(Plug.Test.init_test_session(conn, %{"api_token" => read}), editor)
      render_async(view, 5_000)
      params = Map.merge(EditorPost.marks(view), %{"doc" => %{"excerpt" => "Changed"}})

      socket = :sys.get_state(view.pid).socket
      gate = Enum.find(socket.private.lifecycle.handle_event, &(&1.id == :studio_caps_gate))

      # CONTROL: the read seat may make this save.
      assert Caps.reader_write_allowed?("save", params, socket.assigns)
      assert {:cont, _} = gate.function.("save", params, socket)

      scoped = Phoenix.Component.assign(socket, :api_token, token_struct!(tasks))
      refute Caps.reader_write_allowed?("save", params, scoped.assigns)
      assert {:halt, _} = gate.function.("save", params, scoped)

      {:ok, before} = Content.get_document(Content.draft_id(c.id), c.type, @dataset)
      force_token!(view, token_struct!(tasks))
      render_hook(view, "save", params)

      assert {:ok, %{rev: rev}} = Content.get_document(Content.draft_id(c.id), c.type, @dataset)
      assert rev == before.rev, "a tasks token saved through the Desk"
    end

    test "Caps.desk_comment_access gives a tasks token :none",
         %{conn: conn, c: c, read: read, tasks: tasks} do
      view = desk(%{c | conn: Plug.Test.init_test_session(conn, %{"api_token" => read})})
      assigns = :sys.get_state(view.pid).socket.assigns

      refute Caps.desk_comment_access(assigns, assigns.caps) == :none

      assert Caps.desk_comment_access(%{assigns | api_token: token_struct!(tasks)}, assigns.caps) ==
               :none
    end
  end

  # ── helpers ───────────────────────────────────────────────────────────────

  defp token!(perms, ws_id) do
    raw = "tasks-studio-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(raw, "tasks-studio", @dataset, perms, ws_id)
    raw
  end

  defp token_struct!(raw), do: Repo.get_by!(ApiToken, token_hash: ApiToken.hash_token(raw))

  defp session_id!(raw) do
    {:ok, sid} = Auth.create_token_session(raw, token_struct!(raw))
    sid
  end

  defp session_rows(raw) do
    import Ecto.Query
    id = token_struct!(raw).id
    Repo.aggregate(from(s in TokenSession, where: s.api_token_id == ^id), :count)
  end

  defp bare_socket,
    do: %Phoenix.LiveView.Socket{
      endpoint: BarkparkWeb.Endpoint,
      assigns: %{__changed__: %{}, flash: %{}}
    }

  # What a LiveAuth that let the token through would leave on the socket.
  defp force_token!(view, %ApiToken{} = token) do
    :sys.replace_state(view.pid, fn %{socket: socket} = state ->
      %{state | socket: Phoenix.Component.assign(socket, :api_token, token)}
    end)
  end

  defp reader_writes!(c, policy) do
    {:ok, schema} = Content.resolve_schema(c.type, @dataset)

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => c.type,
          "title" => schema.title,
          "visibility" => "public",
          "fields" => schema.fields,
          "readerWrites" => policy
        },
        @dataset
      )
  end

  defp comments_on(c) do
    Content.list_documents("studioComment", @dataset,
      perspective: :raw,
      filter_map: %{"documentId" => c.id}
    )
  end
end
