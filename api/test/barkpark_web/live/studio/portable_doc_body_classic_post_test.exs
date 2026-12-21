defmodule BarkparkWeb.Studio.PortableDocBodyClassicPostTest do
  @moduledoc """
  task-6fc0bad8ca9562da. A `body` declared PortableDoc (`"format":
  "portableDoc"`, or `"editor": "blocks"`) stored `[]`. The desk and the
  studio draw the block canvas for it, which posts no `doc[body]`: so a
  Classic post with words there is stale or forged.

  Before, `Forms.historical_body_blocks/1` read the `[]` as an empty
  PortableDoc block list and backed `body` with it: A's words were dropped
  with no banner. Now the save is refused and says why; nothing is written
  to `body`, and no Portable Text ever is.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText

  alias Barkpark.Content
  alias Barkpark.Content.Document
  alias Barkpark.Content.PortableText
  alias Barkpark.Repo
  alias BarkparkWeb.PageSeen
  alias BarkparkWeb.Studio.StudioLive.PostIdentity

  @moduletag :studio_live

  @why "This body is edited in the block editor. Reload to edit it there."

  setup %{conn: conn}, do: setup_doc(conn)

  defp row(c),
    do: Repo.get_by!(Document, doc_id: "drafts." <> c.id, type: c.type, dataset: "production")

  defp declare!(c, decl) do
    {:ok, schema} = Content.get_schema(c.type, "production")

    fields =
      Enum.map(schema.fields, fn
        %{"name" => "body"} = f -> Map.merge(f, decl)
        f -> f
      end)

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => c.type, "title" => "Object rich text", "fields" => fields},
        "production"
      )
  end

  defp put_body(c, value) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, "production")

    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{
          "doc_id" => "drafts." <> c.id,
          "title" => doc.title,
          "content" => Map.put(doc.content, "body", value)
        },
        "production"
      )
  end

  defp tab(c, surface) do
    path =
      case surface do
        :desk -> "#{c.root}/_desk/#{c.type};#{c.id}"
        :studio -> "#{c.root}/#{c.type}/#{c.id}"
      end

    {:ok, view, _html} = live(c.conn, path)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  defp page(view), do: view |> PageSeen.seen() |> Map.put("v", 2)

  defp send_doc(view, :autosave, doc) do
    view
    |> element("#editor-form")
    |> render_change(%{
      "_target" => ["doc", "body"],
      "doc" => doc,
      "_bp_seen" => Jason.encode!(page(view))
    })
  end

  defp send_doc(view, :save, doc) do
    %{editor_doc: d, dataset: ds} = :sys.get_state(view.pid).socket.assigns

    render_hook(view, "save", %{
      "_target" => ["doc", "body"],
      "doc" => doc,
      "_bp_seen" => Jason.encode!(page(view)),
      "_bp_doc" => PostIdentity.value(ds, d.type, d.doc_id)
    })
  end

  for surface <- [:desk, :studio],
      how <- [:autosave, :save],
      {label, decl} <- [
        {"format portableDoc", %{"format" => "portableDoc"}},
        {"editor blocks", %{"editor" => "blocks"}}
      ] do
    @surface surface
    @how how
    @decl decl

    test "#{surface} #{how} (#{label}): A's words posted on a stored [] are refused with the reason, never dropped silently",
         c do
      declare!(c, @decl)
      put_body(c, [])
      a = tab(c, @surface)

      # The page draws the block canvas, not the Classic editor: no page
      # posts words as `doc[body]` here.
      assert has_element?(a, ~s([data-test-id="field-canvas"][data-field="body"]))
      refute render(a) =~ ~s(name="doc[body]")
      before = row(c)

      html = send_doc(a, @how, %{"title" => before.title, "body" => "<p>new A</p>"})

      # Before: [] kept, the save said "Saved", no word of why.
      assert html =~ @why, "A was not told why the words were not saved"

      after_post = row(c)
      assert after_post.content["body"] == []
      refute PortableText.value?(after_post.content["body"])
      assert after_post.rev == before.rev
    end
  end

  for surface <- [:desk, :studio], how <- [:autosave, :save] do
    @surface surface
    @how how

    test "#{surface} #{how}: a post with no words on a stored [] saves the rest", c do
      declare!(c, %{"format" => "portableDoc"})
      put_body(c, [])
      a = tab(c, @surface)

      html = send_doc(a, @how, %{"title" => "T1", "body" => "<p><br></p>"})

      refute html =~ @why
      assert row(c).title == "T1"
      assert row(c).content["body"] == []
    end
  end
end
