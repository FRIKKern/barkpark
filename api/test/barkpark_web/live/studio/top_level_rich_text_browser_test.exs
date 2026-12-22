defmodule BarkparkWeb.Studio.TopLevelRichTextBrowserTest do
  @moduledoc """
  task-bb19ab06ab1e87b2, in Chrome: a word typed in a top-level rich text
  leaves the custom block, the inline object, the marks and the links beside
  it as they were stored.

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

  defp block(key, spans, defs \\ []) do
    %{
      "_type" => "block",
      "_key" => key,
      "style" => "normal",
      "markDefs" => defs,
      "children" => spans
    }
  end

  defp span(key, text, marks \\ []),
    do: %{"_type" => "span", "_key" => key, "text" => text, "marks" => marks}

  # The stored value; `first` and `last` are its first and its last words.
  defp value(first, last) do
    [
      block("k1", [span("a", first)]),
      %{"_type" => "pic", "_key" => "p1", "caption" => "Pic", "crop" => %{"x" => 0.5}},
      block(
        "k2",
        [
          span("b", last),
          %{"_type" => "chip", "_key" => "o1", "label" => "Chip", "ref" => %{"id" => 7}},
          span("c", " noted", ["m1"]),
          span("d", " marked", ["highlight"]),
          span("e", " linked", ["m2"])
        ],
        [
          %{"_type" => "note", "_key" => "m1", "text" => "a note"},
          %{"_type" => "link", "_key" => "m2", "href" => "https://x.example/", "why" => "kept"}
        ]
      )
    ]
  end

  defp html(first, last),
    do: ~s(<p>#{first}</p><p>#{last}<a href="https://x.example/">linked</a></p>)

  defp content(first, last) do
    blocks = value(first, last)
    # `body` is a legacy field: its value, not its schema, says it holds blocks.
    %{"text" => blocks, "body" => blocks, "blurb" => %{"nob" => html(first, last)}}
  end

  @tag :studio_browser
  test "a word typed in a top-level rich text keeps everything beside it" do
    n = System.unique_integer([:positive])
    {type, id} = {"top_rt_#{n}", "top-rt-#{n}"}

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Top level rich text",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "text", "title" => "Text", "type" => "richText"},
            %{"name" => "body", "title" => "Body", "type" => "richText"},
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

    {:ok, _} =
      Content.create_document(
        type,
        %{"doc_id" => id, "title" => "T", "content" => content("intro", "say ")},
        @dataset
      )

    server = start_supervised!({Bandit, plug: @endpoint, ip: {127, 0, 0, 1}, port: 0})
    assert {:ok, {_, port}} = ThousandIsland.listener_info(server)

    browser =
      Port.open({:spawn_executable, System.find_executable("node")}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: [
          Path.expand("../../../support/top_level_rich_text_browser.mjs", __DIR__),
          "http://localhost:#{port}",
          scoped_studio("/d/#{@dataset}/studio/_desk/#{type};#{id}"),
          "doc[text]",
          "doc[body]",
          "doc[blurb].nob"
        ]
      ])

    try do
      assert Port.command(browser, Jason.encode!(cookies()) <> "\n")
      drawn = said(browser, "typed\n")

      # The autosave waits half a second after the last change. When the value
      # is never the expected one, the assertion shows what was stored.
      expected = content("introtyped", "Xxsay ")
      Enum.any?(1..5, fn _ -> eventually(fn -> stored(type, id) == expected end) end)
      saved = stored(type, id)

      for field <- ["text", "body", "blurb"], saved[field] != expected[field] do
        IO.puts(
          "\n#{field} was stored as\n#{inspect(saved[field], pretty: true, limit: :infinity)}"
        )
      end

      if saved != expected, do: IO.puts("\nThe page:\n#{drawn}")
      assert saved == expected
      assert Port.command(browser, "read\n")
    after
      if Port.info(browser), do: Port.close(browser)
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
