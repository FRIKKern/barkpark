defmodule BarkparkWeb.Studio.BigRichTextUntouchedAutosaveCostTest do
  @moduledoc """
  task-b053fb1c828b5f2c. An autosave of a document whose rich text holds 50k
  inline objects, a custom block and an empty paragraph. When another field is
  changed the text is posted as it was drawn, and telling a removed block from
  an untouched text must cost no parse there: main at da3f899fd8 spent 129.6M
  reductions with the text in `body` and 151.3M with it in an object.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText
  import BarkparkWeb.RichTextRemoval, only: [marked: 2]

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

  # What one post costs the page's process, in millions of reductions.
  defp spent(view, what, target, fields) do
    reductions = fn -> elem(Process.info(view.pid, :reductions), 1) end
    _ = :sys.get_state(view.pid)
    before = reductions.()
    send_post(view, target, fields)
    spent = Float.round((reductions.() - before) / 1.0e6, 1)
    IO.puts("\n50k inline objects, #{what}: #{spent}M reductions")
    spent
  end

  # The bounds: another field changed, the custom block taken out. One more
  # parse of the text is about 11M: more than the first has over main's.
  for {place, untouched, removed} <- [{:body, 140, 205}, {:object, 162, 205}] do
    @place place
    @untouched untouched
    @removed removed

    test "#{place}: another field's autosave, then a removal, under their bounds", c do
      id = c.id <> "-big"
      small = [block("q1", "second")]
      {at, name} = if @place == :body, do: {["body"], "body"}, else: {["meta", "rt"], "meta"}

      content =
        put_in(
          %{"body" => small, "meta" => %{"label" => "l0", "rt" => small}},
          at,
          big()
        )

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

      post = fn body, rt ->
        %{
          "doc" => %{"title" => "T0", "body" => body},
          "doc[meta].label" => "l1",
          "doc[meta].rt" => rt,
          "_bp_seen" => a |> PageSeen.seen() |> Map.put("v", 2) |> Jason.encode!()
        }
      end

      [body, rt] = Enum.map([content["body"], content["meta"]["rt"]], &PortableText.to_html/1)
      cost = spent(a, "#{name}, another field", "doc[meta].label", post.(body, rt))
      assert stored(c) == put_in(content, ["meta", "label"], "l1")
      assert cost < @untouched

      left = List.delete_at(big(), 1)
      html = marked(PortableText.to_html(left), [Enum.at(big(), 1)])

      cost =
        if @place == :body,
          do: spent(a, "body, a block taken out", "doc[body]", post.(html, rt)),
          else: spent(a, "meta, a block taken out", "doc[meta].rt", post.(body, html))

      assert get_in(stored(c), at) == left
      assert cost < @removed
    end
  end
end
