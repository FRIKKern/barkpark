defmodule BarkparkWeb.Studio.DeskDiscardRevFenceTest do
  @moduledoc """
  Discard draft is fenced on the draft the page shows (task-1c2abacebe9e2402).

  A's editor can show an old draft: a doc_updated it never heard (the
  read-then-subscribe window, task-1cbb3d6d6ddd4abf), or a kept desk read.
  Discard used to delete whatever draft the store held at the press, B's newer
  words included, with no word to A. It now passes the rev A's editor shows;
  a newer draft is kept and A's editor shows it.

  B's write here goes straight to the row, with no broadcast, so A's page never
  hears it: the case of the missed frame.
  """
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Content.{Document, Writer}
  alias Barkpark.Repo
  alias Barkpark.Tenancy

  @dataset "production"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "dfence_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Discard fence #{n}",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    id = "dfence-#{n}"

    {:ok, _} =
      Content.create_document(type, %{"doc_id" => id, "title" => "Pub words"}, @dataset)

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
    raw = "dfence-token-" <> Ecto.UUID.generate()
    ws = Tenancy.get_default_workspace()
    {:ok, _} = Auth.create_token(raw, "dfence", @dataset, ["read", "write", "admin"], ws.id)
    Plug.Test.init_test_session(conn, %{"api_token" => raw})
  end

  defp path_for(ctx, :desk), do: "#{ctx.root}/_desk/#{ctx.type};#{ctx.id}"
  defp path_for(ctx, :studio), do: "#{ctx.root}/#{ctx.type}/#{Content.draft_id(ctx.id)}"

  defp open(ctx, surface) do
    {:ok, view, _html} = live(ctx.conn, path_for(ctx, surface))
    render_async(view, 5_000)
    assert has_element?(view, ~s(#editor-form input[name="doc[title]"][value="A draft"]))
    view
  end

  # B's save, as the store sees it, with no frame to A.
  defp unheard_save(ctx, title) do
    did = Content.draft_id(ctx.id)

    {1, _} =
      Repo.update_all(
        from(d in Document, where: d.doc_id == ^did and d.type == ^ctx.type),
        set: [title: title, rev: Writer.generate_rev()]
      )
  end

  # B's save through the store: A's socket hears its frame and shows it.
  defp heard_save(ctx, view, title) do
    {:ok, _} =
      Content.upsert_document(
        ctx.type,
        %{"doc_id" => Content.draft_id(ctx.id), "title" => title},
        @dataset
      )

    assert eventually(fn -> title_shown?(view, title) end), "A never heard B's save"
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

    test "#{surface}: a discard from an older draft keeps B's newer draft and shows it", ctx do
      view = open(ctx, @surface)
      unheard_save(ctx, "B newer")

      discard(view)

      assert draft_title(ctx) == "B newer", "the discard deleted B's newer draft"

      assert has_element?(
               view,
               flash_sel(@surface),
               "The document changed since you loaded it"
             ),
             "A was not told the draft changed"

      assert eventually(fn -> title_shown?(view, "B newer") end),
             "A's editor does not show the newer draft"
    end

    # #29825 r1 review: a frame A took in carried no rev, so after the first
    # save A heard the fence was off.
    test "#{surface}: after a heard save from B, a discard from before C's unheard save keeps C's draft",
         ctx do
      view = open(ctx, @surface)
      heard_save(ctx, view, "B heard")
      unheard_save(ctx, "C newer")

      discard(view)

      assert draft_title(ctx) == "C newer", "the discard deleted C's newer draft"

      assert has_element?(
               view,
               flash_sel(@surface),
               "The document changed since you loaded it"
             )

      assert eventually(fn -> title_shown?(view, "C newer") end)

      # A now sees C's draft: a second press discards it.
      discard(view)
      assert draft_title(ctx) == nil
      assert has_element?(view, flash_sel(@surface), "Draft discarded")
    end

    test "#{surface}: after a heard save from B, a discard discards B's draft", ctx do
      view = open(ctx, @surface)
      heard_save(ctx, view, "B heard")

      discard(view)

      assert draft_title(ctx) == nil, "the draft A was shown was not discarded"
      assert has_element?(view, flash_sel(@surface), "Draft discarded")
    end

    test "#{surface}: a discard after A's own edit still discards", ctx do
      view = open(ctx, @surface)
      view |> form("#editor-form") |> render_change(%{"doc" => %{"title" => "A typed"}})
      assert draft_title(ctx) == "A typed"

      discard(view)

      assert draft_title(ctx) == nil, "A's own draft was not discarded"
      assert has_element?(view, flash_sel(@surface), "Draft discarded")
    end
  end
end
