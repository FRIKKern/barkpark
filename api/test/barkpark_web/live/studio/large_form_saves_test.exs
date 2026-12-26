defmodule BarkparkWeb.Studio.LargeFormSavesTest do
  @moduledoc """
  An editor form past Plug's 10,000 params is saved. The page sends it packed
  under `_bp_left` (bp-large-form.js; its own test is
  `__large_form_saves.test.mjs`), and Studio and the desk unpack it (`LeftPost`)
  for an autosave and for a save.
  """
  # @impacted-by lib/barkpark_web/live/studio/studio_live/left_post.ex
  # @impacted-by lib/barkpark_web/live/studio/studio_live.ex
  # @impacted-by lib/barkpark_web/live/studio/desk_live.ex
  # @impacted-by lib/barkpark_web/endpoint.ex
  # @impacted-by lib/barkpark_web/studio/caps.ex
  use BarkparkWeb.ConnCase, async: false
  import BarkparkWeb.ObjectRichText, only: [setup_doc: 1, open: 1]
  alias Barkpark.{Auth, Content, Tenancy}
  alias BarkparkWeb.EditorPost

  @moduletag :studio_live

  setup %{conn: conn}, do: setup_doc(conn)

  # The names of inputs the author has not touched, as LiveView sends them. The
  # server drops them, and Plug counts them.
  defp packed(title, more \\ []) do
    unused = Enum.map(1..10_001, &{"_unused_f#{&1}", ""})
    %{"_bp_left" => URI.encode_query([{"doc[title]", title} | more] ++ unused)}
  end

  defp title(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, "production")
    doc.title
  end

  for surface <- [:studio, :desk], event <- ["autosave", "save"] do
    @surface surface
    @event event
    test "#{surface}: #{event} of a form of more than 10,000 params stores what was typed", c do
      view = c |> Map.put(:surface, @surface) |> open()
      EditorPost.hook(view, @event, packed("After"))
      assert title(c) == "After"
    end

    test "#{surface}: a packed #{event} is unpacked once", c do
      view = c |> Map.put(:surface, @surface) |> open()
      EditorPost.hook(view, @event, packed("After", [{"_bp_left", "doc[title]=Inner"}]))
      assert title(c) == "After"
    end

    test "#{surface}: a packed #{event} drawn for another document is not written", c do
      view = c |> Map.put(:surface, @surface) |> open()
      other = Map.put(EditorPost.marks(view), "_bp_doc", ~s(["production","#{c.type}","other"]))
      EditorPost.hook(view, @event, packed("After"), other)
      assert title(c) == "T0"
    end
  end

  # The Studio editor is where a read seat saves (`readerWrites`).
  for event <- ["autosave", "save"], {field, stored} <- [{"title", "After"}, {"body", "T0"}] do
    @event event
    @field field
    @stored stored
    test "a read seat that may change #{field}: a packed #{event} of the title leaves #{stored}",
         c do
      {:ok, schema} = Content.resolve_schema(c.type, "production")

      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => c.type,
            "title" => schema.title,
            "visibility" => "public",
            "fields" => schema.fields,
            "readerWrites" => %{"patchFields" => [@field]}
          },
          "production"
        )

      raw = "large-form-" <> Ecto.UUID.generate()
      ws_id = Tenancy.get_default_workspace().id
      {:ok, _} = Auth.create_token(raw, "large-form", "production", ["read"], ws_id)
      conn = Plug.Test.init_test_session(build_conn(), %{"api_token" => raw})

      view = open(%{c | conn: conn, surface: :studio})
      EditorPost.hook(view, @event, packed("After"))
      assert title(c) == @stored
    end
  end
end
