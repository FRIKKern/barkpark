defmodule BarkparkWeb.Studio.StudioLeaveHoldPrivateFieldTest do
  @moduledoc """
  The viewer clamp (`ViewerClamp`) is for a viewer: a socket that is not
  write-capable. It is not for a writer held by the leave question
  (`LeaveScope.moved?/1`, a patch into another project while a document is
  open). A non-admin writer's form holds the private fields it saves back,
  so a clamp under the hold redacted the form, and the save after Stay
  deleted the private field from the stored document.

  The writer is a non-admin token with read and write. An admin is never
  hit: `Envelope.redact/4` keeps everything for an admin.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Barkpark.TenancyFixtures

  alias Barkpark.{Auth, Content}
  alias BarkparkWeb.ObjectRichText
  alias BarkparkWeb.Studio.StudioLive.{LeaveScope, ViewerClamp}

  @ds "production"
  @secret "held-secret-value"

  setup do
    ws = create_workspace!("lhp-#{System.unique_integer([:positive])}")
    p1 = create_project!(ws, "lhp-one")
    p2 = create_project!(ws, "lhp-two")

    for {p, id} <- [{p1, "kept-doc"}, {p2, "other-doc"}] do
      opts = [workspace_id: ws.id, project_id: p.id]

      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => "post",
            "title" => "Post",
            "visibility" => "public",
            "fields" => [
              %{"name" => "title", "title" => "Title", "type" => "string"},
              %{"name" => "notes", "title" => "Notes", "type" => "string"},
              %{"name" => "secret", "title" => "Secret", "type" => "string", "private" => true}
            ]
          },
          @ds,
          opts
        )

      {:ok, _} =
        Content.create_document(
          "post",
          %{
            "doc_id" => id,
            "title" => "T0",
            "content" => %{"notes" => "one two three", "secret" => @secret}
          },
          @ds,
          opts
        )
    end

    conn = fn perms ->
      raw = "lhp-" <> Ecto.UUID.generate()
      {:ok, _} = Auth.create_token(raw, "lhp", @ds, perms, ws.id)
      Plug.Test.init_test_session(scoped_conn(), %{"api_token" => raw})
    end

    {:ok,
     ws: ws,
     p1: p1,
     conn: conn,
     one: "/w/#{ws.slug}/p/lhp-one/d/#{@ds}/studio/post/kept-doc",
     two: "/w/#{ws.slug}/p/lhp-two/d/#{@ds}/studio/post/other-doc"}
  end

  defp open(conn, path) do
    {:ok, view, _} = live(conn, path)
    render_async(view, 5_000)
    assert ObjectRichText.eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  # A non-admin writer with unsaved words (a conflict with an admin writer),
  # then Back into the other project: the leave question is open.
  defp held_writer(c) do
    a = open(c.conn.(~w(read write)), c.one)
    b = open(c.conn.(~w(read write admin)), c.one)
    assert assigns(a).editor_form["secret"] == @secret

    ObjectRichText.inside(a, fn -> posts(b, "T0", "one twB three") end, fn ->
      posts(a, "T0", "one twA three")
    end)

    render_patch(a, c.two)
    assert has_element?(a, "#studio-leave-dialog")
    assert LeaveScope.moved?(assigns(a))
    a
  end

  defp posts(view, title, notes) do
    view
    |> element("#editor-form")
    |> render_change(%{
      "_target" => ["doc[notes]"],
      "doc" => %{"title" => title, "notes" => notes},
      "_bp_seen" => Jason.encode!(%{"v" => 2})
    })
  end

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  defp stored(c) do
    {:ok, d} =
      Content.get_document("drafts.kept-doc", "post", @ds,
        workspace_id: c.ws.id,
        project_id: c.p1.id
      )

    d.content
  end

  defp remote_save!(c, notes) do
    {:ok, _} =
      Content.upsert_document(
        "post",
        %{
          "doc_id" => "drafts.kept-doc",
          "title" => "T0",
          "content" => Map.merge(stored(c), %{"notes" => notes})
        },
        @ds,
        workspace_id: c.ws.id,
        project_id: c.p1.id
      )
  end

  test "the clamp leaves a writer's document whole under the leave question", c do
    a = held_writer(c)
    socket = :sys.get_state(a.pid).socket
    schema = assigns(a).editor_schema

    {:ok, doc} =
      Content.get_document("drafts.kept-doc", "post", @ds,
        workspace_id: c.ws.id,
        project_id: c.p1.id
      )

    assert ViewerClamp.doc(doc, schema, socket).content["secret"] == @secret

    editor = %{doc: doc, schema: schema, form: Content.doc_to_form(doc, schema)}
    assert ViewerClamp.editor(editor, socket).form["secret"] == @secret
  end

  # Review changes draws every version through `docs/3` (task-a22c68296c66f720).
  test "the Review changes clamp leaves a writer's versions whole under the leave question", c do
    a = held_writer(c)
    socket = :sys.get_state(a.pid).socket
    schema = assigns(a).editor_schema

    {:ok, doc} =
      Content.get_document("drafts.kept-doc", "post", @ds,
        workspace_id: c.ws.id,
        project_id: c.p1.id
      )

    assert [kept, nil] = ViewerClamp.docs([doc, nil], schema, socket)
    assert kept.content["secret"] == @secret
  end

  # A desk pane's read and a hover's read-ahead redact for `viewer/1`'s
  # answer (task-27aec1c173c4e45d): a held writer is not a viewer there either.
  test "a writer under the leave question reads desk panes as a writer", c do
    a = held_writer(c)
    socket = :sys.get_state(a.pid).socket
    schema = assigns(a).editor_schema

    {:ok, doc} =
      Content.get_document("drafts.kept-doc", "post", @ds,
        workspace_id: c.ws.id,
        project_id: c.p1.id
      )

    assert ViewerClamp.viewer(socket) == nil

    assert ViewerClamp.for_viewer(doc, schema, ViewerClamp.viewer(socket)).content["secret"] ==
             @secret
  end

  test "CONTROL: the clamp redacts for a socket that may not write", c do
    view = open(c.conn.(~w(read)), c.one)
    socket = :sys.get_state(view.pid).socket
    schema = assigns(view).editor_schema

    {:ok, doc} =
      Content.get_document(assigns(view).editor_doc.doc_id, "post", @ds,
        workspace_id: c.ws.id,
        project_id: c.p1.id
      )

    assert doc.content["secret"] == @secret
    refute ViewerClamp.doc(doc, schema, socket).content["secret"]
    assert [%{content: content}] = ViewerClamp.docs([doc], schema, socket)
    refute content["secret"]
    refute ViewerClamp.for_viewer(doc, schema, ViewerClamp.viewer(socket)).content["secret"]
    refute render(view) =~ @secret
  end

  test "a writer under the leave question keeps the private field through a remote save, Stay and a save",
       c do
    a = held_writer(c)

    remote_save!(c, "one twC three")

    assert ObjectRichText.eventually(fn ->
             (assigns(a)[:editor_store_doc] || %{}) |> Map.get(:content, %{}) |> Map.get("notes") ==
               "one twC three"
           end)

    a
    |> element(~s(#studio-leave-dialog button[phx-click="desk-leave-stay"][data-modal-focus]))
    |> render_click()

    refute has_element?(a, "#studio-leave-dialog")
    posts(a, "T-stay", "one twD three")
    assert ObjectRichText.eventually(fn -> stored(c)["notes"] == "one twD three" end)
    assert stored(c)["secret"] == @secret
  end
end
