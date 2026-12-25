defmodule BarkparkWeb.Studio.BigObjectRichTextShippedSettingCostTest do
  @moduledoc """
  task-e3b226e2f1f90700: the autosave of `BigObjectRichTextAutosaveCostTest`, an
  object rich text of 50k inline objects, with `:canonical_shape_writes` off, as
  Barkpark ships. The form then takes the text as blocks, custom blocks and
  inline objects included, so its editor stays drawn. The bound is the same.

  Synchronous: it flips that application-wide flag for its own duration.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText

  alias Barkpark.Content
  alias Barkpark.Content.PortableText

  @moduletag :studio_live
  @moduletag timeout: 300_000
  @objects 50_000
  # `BigObjectRichTextAutosaveCostTest`'s bound.
  @bound 135_000_000

  defp big(anchor) do
    chips = for i <- 1..@objects, do: %{"_type" => "chip", "_key" => "o#{i}", "v" => 1}
    tail = block("t", " tail end")["children"]
    [Map.update!(block("k", "head "), "children", &(&1 ++ chips ++ tail)), block("a", anchor)]
  end

  setup %{conn: conn} do
    before = Application.get_env(:barkpark, :canonical_shape_writes)
    on_exit(fn -> Application.put_env(:barkpark, :canonical_shape_writes, before) end)
    Application.put_env(:barkpark, :canonical_shape_writes, false)
    {:ok, setup_doc(conn)}
  end

  defp reductions(pid), do: elem(Process.info(pid, :reductions), 1)

  for seen? <- [true, false] do
    test "canonical writes off, an autosave of a #{@objects}-object rich text, seen=#{seen?}: saved, still an editor, under the bound",
         c do
      c = %{c | id: c.id <> "-big"}
      meta = %{"label" => "l0", "rt" => big("anchor"), "rt2" => [block("q1", "second")]}

      {:ok, _} =
        Content.create_document(
          c.type,
          %{
            "doc_id" => c.id,
            "title" => "T0",
            "content" => %{"body" => [block("b1", "b")], "meta" => meta}
          },
          "production"
        )

      {:ok, a, _} = live(c.conn, "#{c.root}/_desk/#{c.type};#{c.id}")
      render_async(a, 60_000)
      assert eventually(fn -> has_element?(a, "#editor-form") end)
      v = born(a)

      fields = %{
        "doc[meta].label" => "l0",
        "doc[meta].rt" => PortableText.to_html(big("anchor A"))
      }

      fields =
        if unquote(seen?),
          do: Map.put(fields, "_bp_rt_seen", ["doc[meta].rt|#{v.seq}"]),
          else: fields

      _ = :sys.get_state(a.pid)
      r0 = reductions(a.pid)
      send_post(a, "doc[meta].rt", fields)
      spent = reductions(a.pid) - r0

      saved = stored(c)["meta"]["rt"]
      assert List.last(words(saved)) == "anchor A"
      assert length(hd(saved)["children"]) == @objects + 2
      # Blocks in the form, or a plain box is drawn where the editor was.
      assert form(a)["meta"]["rt"] == saved

      # Drawing the text from the start in the render went over it.
      assert spent < @bound, "the autosave spent #{Float.round(spent / 1.0e6, 1)}M reductions"
    end
  end
end
