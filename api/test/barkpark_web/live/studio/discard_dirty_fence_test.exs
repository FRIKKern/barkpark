defmodule BarkparkWeb.Studio.DiscardDirtyFenceTest do
  @moduledoc """
  task-de64c0aaa54ed835: A's form has unsaved edits, and B saves the draft
  with other words. A hears B's frame: the form keeps A's words under the
  banner ("Updated by another user — your unsaved edits are kept"), so B's
  words are not on A's screen. The frame still moved the draft the tab
  names as shown (`Lifecycle.base_doc/1`) to B's, so Discard was fenced on
  B's rev and deleted B's draft.

  Discard now fences on the draft the page shows: under the banner that is
  the one A's form was drawn from, not B's frame. B's draft is kept, A is
  told, and the page reads it; a second press discards what A now sees.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy

  @dataset "production"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "ddfence_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Dirty discard #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "summary", "title" => "Summary", "type" => "string"}
          ]
        },
        @dataset
      )

    id = "ddfence-#{n}"
    {:ok, _} = Content.create_document(type, %{"doc_id" => id, "title" => "Pub words"}, @dataset)
    {:ok, _} = Content.publish_document(id, type, @dataset)

    {:ok, _} =
      Content.upsert_document(
        type,
        %{"doc_id" => Content.draft_id(id), "title" => "A draft"},
        @dataset
      )

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    root = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio"

    {:ok, conn: sign_in(conn), root: root, type: type, id: id}
  end

  defp sign_in(conn) do
    raw = "ddfence-token-" <> Ecto.UUID.generate()
    ws = Tenancy.get_default_workspace()
    {:ok, _} = Auth.create_token(raw, "ddfence", @dataset, ["read", "write", "admin"], ws.id)
    Plug.Test.init_test_session(conn, %{"api_token" => raw})
  end

  defp path_for(ctx, :desk), do: "#{ctx.root}/_desk/#{ctx.type};#{ctx.id}"
  defp path_for(ctx, :studio), do: "#{ctx.root}/#{ctx.type}/#{Content.draft_id(ctx.id)}"

  defp open(ctx, surface) do
    {:ok, view, _html} = live(ctx.conn, path_for(ctx, surface))
    render_async(view, 5_000)
    assert title_shown?(view, "A draft")
    view
  end

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  # A's unsaved edit in `key`, as a save that did not land leaves the form.
  defp dirty(view, key, words) do
    :sys.replace_state(view.pid, fn state ->
      update_in(state.socket.assigns, fn a ->
        Map.merge(a, %{
          editor_dirty: true,
          editor_form: Map.put(a.editor_form, key, words),
          editor_unsaved_keys: MapSet.new([key])
        })
      end)
    end)
  end

  defp b_saves(ctx, title) do
    {:ok, _} =
      Content.upsert_document(
        ctx.type,
        %{"doc_id" => Content.draft_id(ctx.id), "title" => title},
        @dataset
      )
  end

  defp draft_title(ctx) do
    case Content.get_document(Content.draft_id(ctx.id), ctx.type, @dataset) do
      {:ok, doc} -> doc.title
      _ -> nil
    end
  end

  defp discard(view) do
    BarkparkWeb.EditorPost.press(view, "discard-draft", %{})
    BarkparkWeb.EditorPost.press(view, "confirm-discard", %{})
    render_async(view, 5_000)
  end

  # The desk says it as a toast, through its carrier; the old Studio in its banner.
  defp flash_sel(:desk), do: "#dk-flash p"
  defp flash_sel(:studio), do: "#studio-flash .flash"

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  defp title_shown?(view, text),
    do: has_element?(view, ~s(#editor-form input[name="doc[title]"][value="#{text}"]))

  for surface <- [:desk, :studio] do
    @surface surface

    test "#{surface}: A dirty, B saves and A hears it under the banner: Discard keeps B's draft and tells A",
         ctx do
      view = open(ctx, @surface)
      dirty(view, "title", "A unsaved")
      b_saves(ctx, "B words")

      assert eventually(fn -> render(view) && assigns(view).doc_conflict == true end),
             "A's form never kept its edits under the banner"

      refute title_shown?(view, "B words")

      discard(view)

      assert draft_title(ctx) == "B words", "Discard deleted B's draft"

      assert has_element?(
               view,
               flash_sel(@surface),
               "The document changed since you loaded it"
             )

      assert eventually(fn -> title_shown?(view, "B words") end),
             "A's editor does not show B's draft"

      # A now sees B's draft: a second press discards it.
      discard(view)
      assert draft_title(ctx) == nil
      assert has_element?(view, flash_sel(@surface), "Draft discarded")
    end

    # A frame taken in over a dirty form with no clash is drawn: B's words
    # are on A's screen, no banner, and Discard discards them.
    test "#{surface}: A dirty in another field than B's save: Discard discards B's draft", ctx do
      view = open(ctx, @surface)
      dirty(view, "summary", "A sum")
      b_saves(ctx, "B words")

      assert eventually(fn -> render(view) && title_shown?(view, "B words") end)
      refute assigns(view).doc_conflict

      discard(view)

      assert draft_title(ctx) == nil
      assert has_element?(view, flash_sel(@surface), "Draft discarded")
    end
  end
end
