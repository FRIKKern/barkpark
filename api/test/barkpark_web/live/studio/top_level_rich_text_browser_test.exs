defmodule BarkparkWeb.Studio.TopLevelRichTextBrowser.Halt do
  @moduledoc false
  # A before_save hook that refuses a document with "FAIL" in it.
  def lifecycle_hooks, do: %{before_save: [&__MODULE__.halt/1]}

  def halt(%{doc: doc}) do
    if inspect(doc, limit: :infinity, printable_limit: :infinity) =~ "FAIL",
      do: {:halt, "forced by the test"},
      else: :ok
  end

  def halt(_), do: :ok
end

defmodule BarkparkWeb.Studio.TopLevelRichTextBrowserTest do
  @moduledoc """
  task-80969198796a51dd, in Chrome: a word typed in a rich text (at the top, in an object, in a
  row), or a paragraph deleted, changes that and nothing else in the stored value:
  custom blocks, inline objects, annotations, marks and links with every
  field and key they had. So too when the editor is drawn again between two
  edits: another tab of the form, another editor's save, a refused save.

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

  # Every kind of thing a body can hold beside plain words, and spaces a
  # browser writes as no-break spaces: two in a row, and beside an object.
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
      block("k7", [
        span("a", "Two  spaces "),
        %{"_type" => "chip", "_key" => "o2", "label" => "Chip"},
        span("b", " and one at the end ")
      ]),
      block("k5", [span("a", "The words before last")]),
      block("k6", [span("a", "The paragraph to delete")])
    ]
  end

  # `value` with the span `from` changed to `to`.
  defp edited(value, from, to) do
    Enum.map(value, fn
      %{"children" => spans} = block ->
        spans =
          Enum.map(spans, fn
            %{"text" => ^from} = span -> %{span | "text" => to}
            other -> other
          end)

        %{block | "children" => spans}

      other ->
        other
    end)
  end

  # The value with what another editor adds: a custom block, and a paragraph
  # with an object and an annotation in it.
  defp added(value) do
    {head, tail} = Enum.split(value, 2)

    head ++
      [
        %{"_type" => "pic", "_key" => "pB", "caption" => "Theirs", "crop" => %{"x" => 0.1}},
        block(
          "kB",
          [
            span("a", "theirs "),
            %{"_type" => "chip", "_key" => "oB", "label" => "Their chip", "n" => 1},
            span("b", " noted", ["mB"])
          ],
          %{"markDefs" => [%{"_type" => "note", "_key" => "mB", "text" => "their note"}]}
        )
      ] ++ tail
  end

  # What is done, step by step. A map is for the browser. `{:stored, value}`:
  # this is stored now. `{:refused, value}`: it still is, after the autosave.
  # `{:other, value}`: another editor saves this.
  defp rounds do
    say = &edited(&1, "say ", "sayXX ")
    above = &edited(&1, "Words above a box", "Words aboveYY a box")
    two = &edited(&1, "Two  spaces ", "TwoZZ  spaces ")
    v = value()

    [
      {"a word in the paragraph that holds them",
       [%{type: "XX", after: "say"}, {:stored, say.(v)}]},
      {"a word next to a custom block", [%{type: "YY", after: "above"}, {:stored, above.(v)}]},
      {"a paragraph deleted",
       [%{remove: "The paragraph to delete"}, {:stored, Enum.drop(v, -1)}]},
      {"another tab and back between edits",
       [
         %{type: "XX", after: "say"},
         {:stored, say.(v)},
         %{tabs: true},
         %{type: "YY", after: "above"},
         {:stored, v |> say.() |> above.()},
         %{tabs: true},
         %{type: "ZZ", after: "Two"},
         {:stored, v |> say.() |> above.() |> two.()}
       ]},
      {"another editor's save, then an edit",
       [
         {:other, added(v)},
         %{box: "pB"},
         %{type: "XX", after: "say"},
         {:stored, v |> added() |> say.()},
         %{tabs: true},
         %{type: "ZZ", after: "Two"},
         {:stored, v |> added() |> say.() |> two.()}
       ]},
      {"a refused save, another tab and back, the fault corrected",
       [
         %{type: "FAIL", after: "above"},
         {:refused, v},
         %{tabs: true},
         %{erase: 4, after: "aboveFAIL"},
         %{type: "YY", after: "above"},
         {:stored, above.(v)}
       ]}
    ]
  end

  @blurb ~s(<p>One</p><p>say <a href="https://x.example/">two</a> <strong>three</strong></p>)

  # Each kind of place a rich text has: the name of its input, and its path.
  @places [
    {"doc[text]", ["text"]},
    {"doc[body]", ["body"]},
    {"doc[meta].rt", ["meta", "rt"]},
    {"doc[meta].rows[0].rt", ["meta", "rows", 0, "rt"]},
    {"doc[items][1].rt", ["items", 1, "rt"]}
  ]

  @tag :studio_browser
  @tag timeout: 600_000
  test "one edit in a rich text changes that and nothing else" do
    type = "top_rt_#{System.unique_integer([:positive])}"

    text = fn name ->
      %{"name" => name, "title" => name, "type" => "richText", "group" => "main"}
    end

    rt = %{"name" => "rt", "title" => "rt", "type" => "richText"}
    row = %{"type" => "composite", "name" => "row", "title" => "Row", "fields" => [rt]}

    object = fn name, fields ->
      %{"name" => name, "type" => "composite", "fields" => fields, "group" => "main"}
    end

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Top level rich text",
          "visibility" => "public",
          "groups" => [
            %{"name" => "main", "title" => "Main"},
            %{"name" => "other", "title" => "Other"}
          ],
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string", "group" => "main"},
            %{"name" => "note", "title" => "Note", "type" => "string", "group" => "other"},
            text.("text"),
            # A legacy field: its value, not its schema, says it holds blocks.
            text.("body"),
            object.("meta", [rt, %{"name" => "rows", "type" => "arrayOf", "of" => row}]),
            %{"name" => "items", "type" => "arrayOf", "of" => row, "group" => "main"},
            %{
              "name" => "blurb",
              "title" => "Blurb",
              "type" => "localizedText",
              "languages" => ["nob"],
              "format" => "rich",
              "group" => "main"
            }
          ]
        },
        @dataset
      )

    above = [block("s1", [span("a", "The row above")])]

    before = %{
      "text" => value(),
      "body" => value(),
      "blurb" => %{"nob" => @blurb},
      "meta" => %{"rt" => value(), "rows" => [%{"_key" => "r1", "rt" => value()}]},
      "items" => [%{"_key" => "i1", "rt" => above}, %{"_key" => "i2", "rt" => value()}]
    }

    edits =
      for {{what, steps}, i} <- Enum.with_index(rounds()), {name, path} <- @places do
        steps =
          Enum.map(steps, fn
            {kind, value} -> {kind, put_in(before, keys(path), value)}
            step -> step
          end)

        {"#{what}, in #{name}", "#{type}-#{i}-#{:erlang.phash2(name)}", name, steps}
      end

    # A language is stored as the HTML the browser posts, and Chrome writes the
    # space before a link as a no-break space when a word is typed beside it.
    # So the word goes elsewhere: this field has no blocks to lose.
    blurb = %{"nob" => String.replace(@blurb, "One", "OneXX")}

    edits = [
      {"a word in a localized text", type <> "-blurb", "doc[blurb].nob",
       [%{type: "XX", after: "One"}, {:stored, %{before | "blurb" => blurb}}]}
      | edits
    ]

    for {_, id, _, _} <- edits do
      {:ok, _} =
        Content.create_document(
          type,
          %{"doc_id" => id, "title" => "T", "content" => before},
          @dataset
        )
    end

    prior = Barkpark.PluginEnv.capture()
    Barkpark.PluginEnv.put!([BarkparkWeb.Studio.TopLevelRichTextBrowser.Halt])
    on_exit(fn -> Barkpark.PluginEnv.restore(prior) end)

    # Who ended the test's database connection is only said at this level.
    Logger.put_module_level(DBConnection.Connection, :info)
    on_exit(fn -> Logger.delete_module_level(DBConnection.Connection) end)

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
        for {_, id, name, steps} <- edits do
          %{
            path: scoped_studio("/d/#{@dataset}/studio/_desk/#{type};#{id}"),
            name: name,
            steps: Enum.map(steps, &if(is_map(&1), do: &1, else: %{test: true}))
          }
        end
    }

    try do
      assert Port.command(browser, Jason.encode!(plan) <> "\n")
      wrong = Enum.flat_map(edits, &round(browser, type, &1))
      said(browser, "closed\n")

      assert wrong == []
    after
      if Port.info(browser), do: Port.close(browser)
    end
  end

  # One document's steps; each look that found another value than it should.
  defp round(browser, type, {what, id, name, steps}) do
    looks = for {kind, value} <- steps, do: {kind, value}

    for {{kind, want}, i} <- Enum.with_index(looks, 1), reduce: [] do
      wrong ->
        page = said(browser, "look\n")
        saved = look(kind, type, id, want)
        quiet()
        assert Port.command(browser, "go\n")
        lost = differences(want, saved, name)
        what = "#{what}, look #{i}"

        if lost == [] do
          wrong
        else
          IO.puts("\n== #{what}\n#{inspect(lost, pretty: true, limit: :infinity)}\n#{page}")
          wrong ++ [what]
        end
    end
  end

  defp look(:stored, type, id, want) do
    Enum.any?(1..3, fn _ -> eventually(fn -> stored(type, id) == want end) end)
    stored(type, id)
  end

  # Longer than the autosave waits.
  defp look(:refused, type, id, _want) do
    Process.sleep(1_500)
    stored(type, id)
  end

  defp look(:other, type, id, want) do
    {doc, _, _} = Content.fetch_doc_with_draft(type, id, @dataset)

    {:ok, _} =
      Content.upsert_document(
        type,
        %{"doc_id" => doc.doc_id, "title" => doc.title, "content" => want},
        @dataset
      )

    want
  end

  # The blocks that should be stored and are not, and those stored instead, in
  # the text edited; else whatever else differs.
  defp differences(want, want, _name), do: []

  defp differences(want, saved, name) do
    {_, path} = List.keyfind(@places, name, 0, {name, ["blurb"]})
    {was, now} = {List.wrap(get_in(want, keys(path))), List.wrap(get_in(saved, keys(path)))}

    if was == now,
      do: [elsewhere: for({k, v} <- want, saved[k] != v, do: {k, saved[k]})],
      else: [missing: was -- now, instead: now -- was]
  end

  defp keys(path), do: Enum.map(path, &if(is_integer(&1), do: Access.at(&1), else: &1))

  defp stored(type, id) do
    {doc, _, _} = Content.fetch_doc_with_draft(type, id, @dataset)
    Map.take(doc.content, ["text", "body", "blurb", "meta", "items"])
  end

  # Leaving a page ends the reads of its lists, and one ended in the middle of
  # a query takes the test's database connection with it: every page after it
  # was refused. So a page is left when none of them reads, twice in a row.
  # This hides no fault: it is after a look, and a page that reads on, or one
  # that never connects, ends the test red.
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
