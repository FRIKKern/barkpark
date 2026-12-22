defmodule BarkparkWeb.Studio.RichTextDrawnBackBrowserTest do
  @moduledoc """
  task-1d3ebe3d1a3d910a, in Chrome: an edit in a rich text changes that and
  nothing else in what is stored, when an object, a link and a file name beside
  it hold a `<` and a `>`, when two paragraphs use one key, when Enter splits a
  link, in a paragraph with a style of the site's own, and when the page saves in
  the pause between a space and the next word.

  The other tests of this post HTML spelled as Chrome does; here Chrome spells
  it. With `:canonical_shape_writes` off, as Barkpark is delivered, and on. The
  steps are those of `top_level_rich_text_browser.mjs`.
  """
  use BarkparkWeb.ConnCase, async: false

  import BarkparkWeb.ObjectRichText, only: [eventually: 1]

  alias Barkpark.{Auth, Content, Tenancy}

  @dataset "production"
  @nbsp "\u00A0"

  unless System.get_env("BP_STUDIO_BROWSER_TEST") == "1" do
    @moduletag skip: "Set BP_STUDIO_BROWSER_TEST=1 and install Playwright to run the browser test"
  end

  defp block(key, children, more \\ %{}) do
    Map.merge(
      %{
        "_type" => "block",
        "_key" => key,
        "style" => "normal",
        "markDefs" => [],
        "children" => children
      },
      more
    )
  end

  defp span(key, text, marks \\ []),
    do: %{"_type" => "span", "_key" => key, "text" => text, "marks" => marks}

  defp chip(key, value),
    do: %{
      "_type" => "chip",
      "_key" => key,
      "label" => "Chip",
      "url" => value,
      "ref" => [1, value]
    }

  defp link(key, href), do: %{"_type" => "link", "_key" => key, "href" => href, "why" => "a > b"}

  @value ~s(1 > 2 < 3 & "four" 'five' </span><p title="x">)

  # `say` is a word in the first paragraph, `tell` one in the paragraph that uses
  # the same keys for other things.
  defp beside(say, tell) do
    file = %{
      "_type" => "linkAnnotation",
      "_key" => "m2",
      "linkType" => "dam",
      "damFileUrl" => "https://files.example/f.pdf",
      "damFileName" => "a > b <c> 'd'.pdf"
    }

    [
      block(
        "k1",
        [
          span("a", say <> " "),
          chip("o1", @value),
          span("b", " linked", ["m1"]),
          span("c", " file", ["m2"]),
          span("d", " noted", ["m3"])
        ],
        %{
          "remark" => "kept",
          "markDefs" => [
            link("m1", "https://x.example/?a=1>2<3"),
            file,
            %{"_type" => "note", "_key" => "m3", "text" => @value}
          ]
        }
      ),
      block(
        "k2",
        [span("a", tell <> " "), chip("o1", "Other"), span("b", " joined", ["m1"])],
        %{"markDefs" => [link("m1", "https://y.example/")]}
      )
    ]
  end

  defp split(children) do
    m = %{"markDefs" => [link("m1", "https://x.example/?a=1>2")]}
    for {key, spans, more} <- children, do: block(key, spans, Map.merge(m, more))
  end

  # What is done, step by step: a map is for the browser, `{:stored, value}` is
  # what is stored now. Enter is the character "\n" typed.
  defp rounds do
    first = block("k0", [span("a", "The opening words")])
    lead = &block(&1, [span(&2, &3)], %{"style" => "lead"})
    one = &[first, block("k1", [span("a", &1)])]
    r = %{"remark" => "kept"}
    whole = [span("a", "First "), span("b", "annotated", ["m1"]), span("c", " second")]

    [
      {"a word beside an object and links whose values hold `>`", beside("say", "tell"),
       [
         %{type: "XX", after: "say"},
         {:stored, beside("sayXX", "tell")},
         %{type: "YY", after: "tell"},
         {:stored, beside("sayXX", "tellYY")},
         %{tabs: true},
         %{type: "ZZ", after: "sayXX"},
         {:stored, beside("sayXXZZ", "tellYY")}
       ]},
      {"Enter in the middle of a link", [first | split([{"k1", whole, r}])],
       [
         %{type: "\n", after: "anno"},
         {:stored,
          [
            first
            | split([
                {"k1", [span("a", "First "), span("b", "anno", ["m1"])], r},
                {"b2", [span("b2s0", "tated", ["m1"]), span("b2s1", " second")], %{}}
              ])
          ]}
       ]},
      {"a word and Enter in a paragraph with a style of the site's own",
       [first, lead.("k1", "a", "The lead words")],
       [
         %{type: "XX", after: "lead"},
         {:stored, [first, lead.("k1", "a", "The leadXX words")]},
         %{type: "\n", after: "The le"},
         {:stored, [first, lead.("k1", "a", "The le"), lead.("b2", "b2s0", "adXX words")]}
       ]},
      {"a space, a pause, a word", one.("Hello"),
       [
         %{type: " ", after: "Hello"},
         {:stored, one.("Hello" <> @nbsp)},
         %{type: "world", after: "Hello" <> @nbsp},
         {:stored, one.("Hello world")}
       ]},
      {"a no-break space between two words", one.("costs 10#{@nbsp}kg"),
       [
         %{type: " now", after: "kg"},
         {:stored, one.("costs 10#{@nbsp}kg now")},
         %{type: "X", after: "10" <> @nbsp},
         {:stored, one.("costs 10#{@nbsp}Xkg now")}
       ]}
    ]
  end

  for shapes <- [false, true] do
    @shapes shapes

    @tag :studio_browser
    @tag timeout: 300_000
    test "one edit changes that and nothing else, canonical shapes #{shapes}" do
      before = Application.get_env(:barkpark, :canonical_shape_writes)
      on_exit(fn -> Application.put_env(:barkpark, :canonical_shape_writes, before) end)
      Application.put_env(:barkpark, :canonical_shape_writes, @shapes)

      type = "drawn_back_#{System.unique_integer([:positive])}"

      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => type,
            "title" => "Drawn back",
            "visibility" => "public",
            "groups" => [
              %{"name" => "main", "title" => "Main"},
              %{"name" => "other", "title" => "Other"}
            ],
            "fields" => [
              %{"name" => "title", "title" => "Title", "type" => "string", "group" => "main"},
              %{"name" => "note", "title" => "Note", "type" => "string", "group" => "other"},
              %{"name" => "text", "title" => "Text", "type" => "richText", "group" => "main"}
            ]
          },
          @dataset
        )

      edits =
        for {{what, value, steps}, i} <- Enum.with_index(rounds()) do
          id = "#{type}-#{i}"
          attrs = %{"doc_id" => id, "title" => "T", "content" => %{"text" => value}}
          {:ok, _} = Content.create_document(type, attrs, @dataset)
          {what, id, steps}
        end

      assert drive(type, edits) == []
    end
  end

  # Does the edits in Chrome; what was not stored as it should be.
  defp drive(type, edits) do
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
        for {_, id, steps} <- edits do
          %{
            path: scoped_studio("/d/#{@dataset}/studio/_desk/#{type};#{id}"),
            name: "doc[text]",
            steps: Enum.map(steps, &if(is_map(&1), do: &1, else: %{test: true}))
          }
        end
    }

    try do
      assert Port.command(browser, Jason.encode!(plan) <> "\n")

      wrong =
        for {what, id, steps} <- edits,
            {{:stored, want}, i} <- steps |> Enum.filter(&is_tuple/1) |> Enum.with_index(1),
            lost = look(browser, type, id, want),
            do: {"#{what}, look #{i}", lost}

      said(browser, "closed\n")
      wrong
    after
      if Port.info(browser), do: Port.close(browser)
    end
  end

  defp look(browser, type, id, want) do
    page = said(browser, "look\n")
    Enum.any?(1..3, fn _ -> eventually(fn -> stored(type, id) == want end) end)
    now = stored(type, id)
    quiet()
    assert Port.command(browser, "go\n")
    if now != want, do: %{missing: want -- now, instead: now -- want, page: page}
  end

  defp stored(type, id) do
    {doc, _, _} = Content.fetch_doc_with_draft(type, id, @dataset)
    List.wrap(doc.content["text"])
  end

  # A page left while it reads takes the test's database connection with it, so
  # it is left when none of them reads, twice in a row.
  defp quiet do
    still? = fn ->
      Process.sleep(50)
      not Enum.any?(Phoenix.LiveView.Debug.list_liveviews(), &reads?(&1.pid))
    end

    assert eventually(fn -> still?.() and still?.() end)
  end

  # The page handles what it was sent first; a read is a task it started.
  defp reads?(page) do
    _ = Phoenix.LiveView.Debug.socket(page)

    case Process.info(page, :links) do
      {:links, links} -> Enum.any?(links, &(is_pid(&1) and started_by?(&1, page)))
      nil -> false
    end
  end

  defp started_by?(pid, page) do
    with {:dictionary, dictionary} <- Process.info(pid, :dictionary),
         {_, ancestors} <- List.keyfind(dictionary, :"$ancestors", 0) do
      page in ancestors
    else
      _ -> false
    end
  end

  defp cookies do
    raw = "rich-text-drawn-back-" <> Ecto.UUID.generate()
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
