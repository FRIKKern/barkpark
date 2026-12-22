defmodule BarkparkWeb.Studio.TopLevelRichTextBrowserTest do
  @moduledoc """
  task-80969198796a51dd, in Chrome: a word typed in a top-level rich text, or
  a paragraph deleted, changes that and nothing else in the stored value:
  custom blocks, inline objects, annotations, marks and links with every
  field and key they had.

  Posting HTML from a test does not show this. What the page posts is what
  its editor drew, so the drawing has to be the real one.
  """
  use BarkparkWeb.ConnCase, async: false

  import BarkparkWeb.ObjectRichText, only: [eventually: 1]

  alias Barkpark.{Auth, Content, Tenancy}

  @dataset "production"

  unless System.get_env("BP_STUDIO_BROWSER_TEST") == "1" do
    @moduletag skip: "Set BP_STUDIO_BROWSER_TEST=1 and install Playwright to run the browser test"
  end

  defp block(key, spans, more \\ %{}) do
    Map.merge(
      %{
        "_type" => "block",
        "_key" => key,
        "style" => "normal",
        "markDefs" => [],
        "children" => spans
      },
      more
    )
  end

  defp span(key, text, marks \\ []),
    do: %{"_type" => "span", "_key" => key, "text" => text, "marks" => marks}

  # Every kind of thing a body can hold beside plain words.
  defp value do
    [
      block("k1", [span("a", "The opening words")], %{"style" => "h2"}),
      block("k2", [span("a", "Words above a box")]),
      %{"_type" => "pic", "_key" => "p1", "caption" => "Pic", "crop" => %{"x" => 0.5}},
      %{"_type" => "gallery", "_key" => "p2", "items" => [%{"_key" => "i1", "alt" => nil}, "b"]},
      %{"_type" => "divider", "_key" => "p3"},
      block(
        "k3",
        [
          span("a", "say "),
          %{"_type" => "chip", "_key" => "o1", "label" => "Chip", "ref" => %{"id" => 7}},
          span("b", " noted", ["m1"]),
          span("c", " marked", ["highlight", "strong"]),
          span("d", " plain link", ["m2"]),
          span("e", " address", ["m3"]),
          span("f", " document", ["m4"]),
          span("g", " file", ["m5"]),
          span("h", " mail", ["m6", "em"])
        ],
        %{
          "remark" => "kept",
          "markDefs" => [
            %{"_type" => "note", "_key" => "m1", "text" => "a note", "by" => ["x"]},
            %{"_type" => "link", "_key" => "m2", "href" => "https://x.example/", "why" => "w"},
            %{
              "_type" => "linkAnnotation",
              "_key" => "m3",
              "linkType" => "external",
              "url" => "https://y.example/?a=1&b=2",
              "openInNewTab" => false,
              "tracking" => %{"id" => "t1"}
            },
            %{
              "_type" => "linkAnnotation",
              "_key" => "m4",
              "linkType" => "internal",
              "internalLink" => %{"_type" => "reference", "_ref" => "doc-1", "_weak" => true},
              "linkParams" => "page=2"
            },
            %{
              "_type" => "linkAnnotation",
              "_key" => "m5",
              "linkType" => "dam",
              "damFileUrl" => "https://files.example/f.pdf",
              "damFileName" => "f.pdf"
            },
            %{
              "_type" => "linkAnnotation",
              "_key" => "m6",
              "linkType" => "email",
              "email" => "a@x.example"
            }
          ]
        }
      ),
      block("k4", [span("a", "A point")], %{"listItem" => "bullet", "level" => 1}),
      %{"_type" => "quote", "_key" => "p4", "text" => "A quote", "author" => %{"name" => "N"}},
      block("k5", [span("a", "The words before last")]),
      block("k6", [span("a", "The paragraph to delete")])
    ]
  end

  # `value/0` with one word typed into it.
  defp typed(key, from, to) do
    Enum.map(value(), fn
      %{"_key" => ^key} = block ->
        Map.update!(block, "children", fn spans ->
          Enum.map(spans, fn
            %{"text" => ^from} = span -> %{span | "text" => to}
            other -> other
          end)
        end)

      other ->
        other
    end)
  end

  # What the editor does, and what is then stored.
  defp rounds do
    [
      {"a word in the paragraph that holds them", %{find: "say", type: "XX"},
       typed("k3", "say ", "sayXX ")},
      {"a word next to a custom block", %{find: "above", type: "XX"},
       typed("k2", "Words above a box", "Words aboveXX a box")},
      {"a paragraph deleted", %{remove: "The paragraph to delete"}, Enum.drop(value(), -1)}
    ]
  end

  @blurb ~s(<p>One</p><p>say <a href="https://x.example/">two</a> <strong>three</strong></p>)

  @tag :studio_browser
  @tag timeout: 180_000
  test "one edit in a top-level rich text changes that and nothing else" do
    type = "top_rt_#{System.unique_integer([:positive])}"
    text = fn name -> %{"name" => name, "title" => name, "type" => "richText"} end

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Top level rich text",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            text.("text"),
            # A legacy field: its value, not its schema, says it holds blocks.
            text.("body"),
            %{
              "name" => "blurb",
              "title" => "Blurb",
              "type" => "localizedText",
              "languages" => ["nob"],
              "format" => "rich"
            }
          ]
        },
        @dataset
      )

    before = %{"text" => value(), "body" => value(), "blurb" => %{"nob" => @blurb}}

    edits =
      for {{what, edit, want}, i} <- Enum.with_index(rounds()), field <- ["text", "body"] do
        id = "#{type}-#{i}-#{field}"
        {what <> ", in " <> field, id, "doc[#{field}]", edit, %{before | field => want}}
      end

    # A language is stored as the HTML the browser posts, and Chrome writes the
    # space before a link as a no-break space when a word is typed beside it.
    # So the word goes elsewhere: this field has no blocks to lose.
    blurb = %{"nob" => String.replace(@blurb, "One", "OneXX")}

    edits = [
      {"a word in a localized text", type <> "-blurb", "doc[blurb].nob",
       %{find: "One", type: "XX"}, %{before | "blurb" => blurb}}
      | edits
    ]

    for {_, id, _, _, _} <- edits do
      {:ok, _} =
        Content.create_document(
          type,
          %{"doc_id" => id, "title" => "T", "content" => before},
          @dataset
        )
    end

    server = start_supervised!({Bandit, plug: @endpoint, ip: {127, 0, 0, 1}, port: 0})
    assert {:ok, {_, port}} = ThousandIsland.listener_info(server)

    browser =
      Port.open({:spawn_executable, System.find_executable("node")}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: [Path.expand("../../../support/top_level_rich_text_browser.mjs", __DIR__)]
      ])

    plan = %{
      origin: "http://localhost:#{port}",
      cookies: cookies(),
      edits:
        for {_, id, name, edit, _} <- edits do
          path = scoped_studio("/d/#{@dataset}/studio/_desk/#{type};#{id}")
          Map.merge(edit, %{path: path, name: name})
        end
    }

    try do
      assert Port.command(browser, Jason.encode!(plan) <> "\n")

      wrong =
        for {what, id, _, _, want} <- edits, reduce: [] do
          wrong ->
            page = said(browser, "edited\n")
            Enum.any?(1..3, fn _ -> eventually(fn -> stored(type, id) == want end) end)
            saved = stored(type, id)
            assert Port.command(browser, "saved\n")
            if saved == want, do: wrong, else: [{what, differences(want, saved), page} | wrong]
        end

      for {what, lost, page} <- Enum.reverse(wrong) do
        IO.puts("\n== #{what}\n#{inspect(lost, pretty: true, limit: :infinity)}\n#{page}")
      end

      assert Enum.map(wrong, &elem(&1, 0)) == []
      said(browser, "closed\n")
    after
      if Port.info(browser), do: Port.close(browser)
    end
  end

  # The blocks that should be stored and are not, and those stored instead.
  defp differences(want, saved) do
    for {field, was} <- want, now = saved[field], was != now do
      {field,
       missing: List.wrap(was) -- List.wrap(now), instead: List.wrap(now) -- List.wrap(was)}
    end
  end

  defp stored(type, id) do
    {doc, _, _} = Content.fetch_doc_with_draft(type, id, @dataset)
    Map.take(doc.content, ["text", "body", "blurb"])
  end

  defp cookies do
    raw = "top-level-rich-text-" <> Ecto.UUID.generate()
    workspace_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "rich text", @dataset, ~w(read write), workspace_id)
    signed_in = post(scoped_conn(), "/login", %{"token" => raw})
    assert redirected_to(signed_in, 302)
    fetch_cookies(recycle_scoped(signed_in)).req_cookies
  end

  defp said(browser, words, output \\ "") do
    receive do
      {^browser, {:data, data}} ->
        output = output <> data
        if output =~ words, do: output, else: said(browser, words, output)

      {^browser, {:exit_status, status}} ->
        flunk("The browser script ended (#{status}): #{output}")
    after
      45_000 -> flunk("The browser script went quiet: #{output}")
    end
  end
end
