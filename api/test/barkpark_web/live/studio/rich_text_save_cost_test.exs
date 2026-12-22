defmodule BarkparkWeb.Studio.RichTextSaveCostTest do
  @moduledoc """
  What one typed word costs the page's process, from the post until it has
  drawn the form again: a rich text of an ordinary length and one with 50,000
  inline objects, at the top level and in an object. The numbers are printed;
  the limit for the large one is in `big_object_rich_text_autosave_cost_test.exs`.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText

  alias Barkpark.Content
  alias Barkpark.Content.PortableText
  alias BarkparkWeb.PageSeen

  @moduletag :studio_live
  @moduletag timeout: 300_000

  setup %{conn: conn} do
    c = setup_doc(conn)
    {:ok, schema} = Content.get_schema(c.type, "production")
    text = %{"name" => "text", "title" => "Text", "type" => "richText"}

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => c.type,
          "title" => "O",
          "visibility" => "public",
          "fields" => schema.fields ++ [text]
        },
        "production"
      )

    {:ok, c}
  end

  defp chips(range), do: for(i <- range, do: %{"_type" => "chip", "_key" => "o#{i}", "v" => 1})

  # An article: 60 paragraphs, a custom block after every sixth, an inline
  # object in every third.
  defp value(:ordinary) do
    words = String.duplicate("Some words of a paragraph. ", 12)

    for i <- 1..60, reduce: [block("a", "anchor")] do
      acc ->
        paragraph = block("k#{i}", words)

        paragraph =
          if rem(i, 3) == 0,
            do: Map.update!(paragraph, "children", &(&1 ++ chips(i..i))),
            else: paragraph

        pic = %{"_type" => "pic", "_key" => "p#{i}", "caption" => "Pic #{i}"}
        acc ++ if(rem(i, 6) == 0, do: [paragraph, pic], else: [paragraph])
    end
  end

  defp value(:very_large) do
    [
      block("a", "anchor"),
      %{"_type" => "pic", "_key" => "p1", "caption" => "Pic"},
      Map.update!(block("k", "head "), "children", &(&1 ++ chips(0..49_999)))
    ]
  end

  for size <- [:ordinary, :very_large], place <- [:text, :object] do
    @size size
    @place place

    test "a word typed in #{place}, #{size}", c do
      value = value(@size)

      {path, name} =
        if @place == :text, do: {["text"], "doc[text]"}, else: {["meta", "rt"], "doc[meta].rt"}

      content = put_in(%{"text" => [block("t", "t")], "meta" => %{"label" => "l0"}}, path, value)

      {:ok, _} =
        Content.upsert_document(
          c.type,
          %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => content},
          "production"
        )

      {:ok, view, _} = live(c.conn, "#{c.root}/_desk/#{c.type};#{c.id}")
      render_async(view, 60_000)
      assert eventually(fn -> has_element?(view, "#editor-form") end)

      costs =
        for n <- 1..5 do
          typed = PortableText.to_html([block("a", "anchor#{n}") | tl(value)])
          seen = view |> PageSeen.seen() |> Map.put("v", 2) |> Jason.encode!()

          doc =
            if @place == :text, do: %{"title" => "T0", "text" => typed}, else: %{"title" => "T0"}

          params = %{"doc" => doc, "_target" => [name], "_bp_seen" => seen}

          params =
            if @place == :object,
              do:
                Map.merge(params, %{
                  "doc[meta].rt" => typed,
                  "_bp_rt_seen" => ["doc[meta].rt|9000000000000000000"]
                }),
              else: params

          form = element(view, "#editor-form")
          _ = :sys.get_state(view.pid)
          before = reductions(view)
          {us, _} = :timer.tc(fn -> render_change(form, params) end)
          spent = reductions(view) - before
          assert get_in(stored(c), path) == [block("a", "anchor#{n}") | tl(value)]
          {spent / 1.0e6, us / 1000}
        end

      {spent, ms} = Enum.unzip(costs)

      IO.puts(
        "\nSAVE COST #{@place} #{@size}: #{middle(spent)}M reductions, #{middle(ms)} ms " <>
          "(all: #{Enum.map_join(ms, ", ", &round/1)} ms)"
      )
    end
  end

  defp reductions(view), do: elem(Process.info(view.pid, :reductions), 1)
  defp middle(numbers), do: numbers |> Enum.sort() |> Enum.at(2) |> Float.round(1)
end
