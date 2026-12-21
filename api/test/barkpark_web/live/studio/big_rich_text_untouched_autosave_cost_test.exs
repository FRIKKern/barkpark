defmodule BarkparkWeb.Studio.BigRichTextUntouchedAutosaveCostTest do
  @moduledoc """
  task-b053fb1c828b5f2c. An autosave of another field of a document whose
  rich texts hold 50k inline objects, a custom block and an empty paragraph:
  the rich texts are posted as they were drawn. Telling a removed block from
  an untouched text must not cost a parse of its own there, on top of what
  #29288 left. Main at da3f899fd8 spent 129.6M reductions on `body` and
  151.3M on the object; measured here 123.6M and 101.1M.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText

  alias Barkpark.Content
  alias Barkpark.Content.PortableText
  alias BarkparkWeb.PageSeen

  @moduletag :studio_live
  @moduletag timeout: 300_000
  @objects 50_000

  defp big do
    objects = for i <- 0..(@objects - 1)//1, do: %{"_type" => "chip", "_key" => "o#{i}", "v" => 1}
    span = fn k, t -> %{"_type" => "span", "_key" => k, "text" => t, "marks" => []} end

    [
      %{block("k", "") | "children" => [span.("h", "head ")] ++ objects ++ [span.("t", " end")]},
      %{"_type" => "pic", "_key" => "p1", "caption" => "Pic"},
      block("e1", ""),
      block("a", "anchor")
    ]
  end

  setup %{conn: conn}, do: {:ok, setup_doc(conn)}

  defp reductions(pid), do: elem(Process.info(pid, :reductions), 1)

  for {place, bound} <- [body: 140, object: 125] do
    @place place
    @bound bound * 1_000_000

    test "#{place}: another field's autosave keeps the text, under the bound", c do
      id = c.id <> "-big"
      small = [block("q1", "second")]

      content =
        case @place do
          :body -> %{"body" => big(), "meta" => %{"label" => "l0", "rt" => small}}
          :object -> %{"body" => small, "meta" => %{"label" => "l0", "rt" => big()}}
        end

      {:ok, _} =
        Content.create_document(
          c.type,
          %{"doc_id" => id, "title" => "T0", "content" => content},
          "production"
        )

      c = %{c | id: id}
      {:ok, a, _} = live(c.conn, "#{c.root}/_desk/#{c.type};#{c.id}")
      render_async(a, 60_000)
      assert eventually(fn -> has_element?(a, "#editor-form") end)
      seen = a |> PageSeen.seen() |> Map.put("v", 2) |> Jason.encode!()

      fields = %{
        "doc" => %{"title" => "T0", "body" => PortableText.to_html(content["body"])},
        "doc[meta].label" => "l1",
        "doc[meta].rt" => PortableText.to_html(content["meta"]["rt"]),
        "_bp_seen" => seen
      }

      _ = :sys.get_state(a.pid)
      r0 = reductions(a.pid)
      send_post(a, "doc[meta].label", fields)
      spent = reductions(a.pid) - r0

      assert stored(c) == put_in(content, ["meta", "label"], "l1")
      assert spent < @bound, "the autosave spent #{Float.round(spent / 1.0e6, 1)}M reductions"
    end
  end
end
