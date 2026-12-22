defmodule BarkparkWeb.Studio.RejoinWordsBrowserTest do
  @moduledoc """
  Words written while the connection was down, in Chrome
  (task-39a0fec32d005c71): the line is cut, a word is typed in a short text and
  in a rich text of a row, or in the texts at the top, and the field is left. The
  line comes back, and they are stored. What another
  editor saved meanwhile is kept: in the fields left alone, and in the very same
  ones. The steps are in `test/support/rejoin_words_browser.mjs`.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, Tenancy}

  @dataset "production"

  unless System.get_env("BP_STUDIO_BROWSER_TEST") == "1" do
    @moduletag skip: "Set BP_STUDIO_BROWSER_TEST=1 and install Playwright to run the browser test"
  end

  @moduletag timeout: 180_000, ownership_timeout: 180_000

  @tag :studio_browser
  test "they are stored, and never over what another editor saved" do
    type = "rejoinwords_#{System.unique_integer([:positive])}"
    field = &%{"name" => &1, "title" => &1, "type" => &2}
    row = %{"type" => "composite", "name" => "row", "title" => "Row"}
    row = Map.put(row, "fields", [field.("name", "string"), field.("text", "richText")])

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Rejoin words",
          "visibility" => "public",
          "fields" => [
            field.("title", "string"),
            field.("short", "string"),
            field.("long", "text"),
            field.("on", "boolean"),
            field.("day", "date"),
            Map.put(field.("kind", "select"), "options", ["a", "b", "c"]),
            Map.merge(field.("lang", "localizedText"), %{
              "languages" => ["en"],
              "format" => "plain"
            }),
            Map.put(field.("rows", "arrayOf"), "of", row),
            Map.merge(field.("blurb", "localizedText"), %{
              "languages" => ["en"],
              "format" => "rich"
            })
          ]
        },
        @dataset
      )

    for id <- ~w(alone same moved left classic language choices choices-classic) do
      {:ok, _} =
        Content.upsert_document(
          type,
          %{"doc_id" => "drafts." <> id, "title" => "Document #{id}", "content" => content()},
          @dataset
        )
    end

    server = start_supervised!({Bandit, plug: @endpoint, ip: {127, 0, 0, 1}, port: 0})
    assert {:ok, {_, port}} = ThousandIsland.listener_info(server)

    browser =
      Port.open({:spawn_executable, System.find_executable("node")}, [
        {:line, 1_000_000},
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: [Path.expand("../../../support/rejoin_words_browser.mjs", __DIR__)]
      ])

    plan = %{
      origin: "http://localhost:#{port}",
      cookies: cookies(),
      desk: scoped_studio("/d/#{@dataset}/studio/_desk/#{type}"),
      classic: scoped_studio("/d/#{@dataset}/studio/#{type}")
    }

    try do
      assert Port.command(browser, Jason.encode!(plan) <> "\n")
      assert answer(browser, type) == []
    after
      if Port.info(browser), do: Port.close(browser)
    end
  end

  defp content do
    %{
      "short" => "Short",
      "on" => false,
      "day" => "2026-01-01",
      "kind" => "a",
      "long" => "Long",
      "lang" => %{"en" => "English"},
      "blurb" => %{"en" => "<p>A blurb</p>"},
      "rows" => [row("a", "First", "Some words"), row("b", "Second", "Other words")]
    }
  end

  defp row(key, name, text),
    do: %{"_type" => "row", "_key" => key, "name" => name, "text" => [block(key, text)]}

  defp block(key, text) do
    span = %{"_type" => "span", "_key" => "s" <> key, "text" => text, "marks" => []}

    %{
      "_type" => "block",
      "_key" => "b" <> key,
      "style" => "normal",
      "markDefs" => [],
      "children" => [span]
    }
  end

  # The browser asks one thing per line that starts with "@@" and waits for the
  # answer. Its other lines are for the reader of the log.
  defp answer(browser, type, part \\ "") do
    receive do
      {^browser, {:data, {:noeol, text}}} ->
        answer(browser, type, part <> text)

      {^browser, {:data, {:eol, text}}} ->
        case part <> text do
          "@@" <> json ->
            case Jason.decode!(json) do
              %{"ask" => "done", "wrong" => wrong} ->
                wrong

              ask ->
                assert Port.command(browser, Jason.encode!(reply(ask, type)) <> "\n")
                answer(browser, type)
            end

          line ->
            IO.puts(line)
            answer(browser, type)
        end

      {^browser, {:exit_status, status}} ->
        flunk("The browser script ended (#{status})")
    after
      60_000 -> flunk("The browser script went quiet")
    end
  end

  # The line is about to go, or the page: when no page reads.
  defp reply(%{"ask" => "quiet"}, _type), do: quiet()

  defp reply(%{"ask" => "stored", "id" => id}, type) do
    doc = stored(type, id)
    Map.put(doc.content, "title", doc.title)
  end

  # Another editor saves: these fields of these rows, a row in front, the blurb.
  defp reply(%{"ask" => "other", "id" => id} = other, type) do
    doc = stored(type, id)

    rows =
      for row <- doc.content["rows"], theirs = other["rows"][row["_key"]] || %{} do
        text = theirs["text"]
        row = Map.merge(row, Map.take(theirs, ["name"]))
        if text, do: %{row | "text" => [block(row["_key"], text)]}, else: row
      end

    rows = if other["front"], do: [row("z", "Their row", "Their row's words") | rows], else: rows
    content = %{doc.content | "rows" => rows, "blurb" => %{"en" => "<p>Their blurb</p>"}}
    content = Map.merge(content, other["fields"] || %{})
    attrs = %{"doc_id" => doc.doc_id, "title" => doc.title, "content" => content}
    {:ok, _} = Content.upsert_document(type, attrs, @dataset)
    "ok"
  end

  defp stored(type, id) do
    {doc, _, _} = Content.fetch_doc_with_draft(type, id, @dataset)
    doc
  end

  # Leaving a page ends the reads of its lists, and one ended in the middle of
  # a query takes the test's database connection with it: every page after it is
  # refused. So a page is left when none reads, twice in a row.
  defp quiet do
    still? = fn ->
      Process.sleep(50)
      not Enum.any?(Phoenix.LiveView.Debug.list_liveviews(), &reads?(&1.pid))
    end

    assert Enum.any?(1..100, fn _ -> still?.() and still?.() end), "a page reads on"
    "ok"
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
    raw = "rejoin-words-" <> Ecto.UUID.generate()
    workspace_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "rejoin words", @dataset, ~w(read write), workspace_id)
    signed_in = post(scoped_conn(), "/login", %{"token" => raw})
    assert redirected_to(signed_in, 302)
    fetch_cookies(recycle_scoped(signed_in)).req_cookies
  end
end
