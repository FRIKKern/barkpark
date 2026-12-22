defmodule BarkparkWeb.Studio.OldPageBrowserTest do
  @moduledoc """
  A page that was open while the server was updated, in Chrome
  (task-80969198796a51dd): the line goes, the server is of another version, the
  line comes back. The page says so and stays, all of it can still be read,
  nothing written in it is stored, and it is loaded again when the person
  presses Reload, not before. The steps are in `test/support/old_page_browser.mjs`.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, Tenancy}
  alias BarkparkWeb.Studio.OldPage

  @dataset "production"

  unless System.get_env("BP_STUDIO_BROWSER_TEST") == "1" do
    @moduletag skip: "Set BP_STUDIO_BROWSER_TEST=1 and install Playwright to run the browser test"
  end

  @moduletag timeout: 180_000, ownership_timeout: 180_000

  @tag :studio_browser
  # Plugins-off: the Sheets session runtime.
  @tag :requires_plugins
  test "it says so, stays, stores nothing, and is loaded again on a press" do
    on_exit(fn -> Application.delete_env(:barkpark, OldPage) end)
    n = System.unique_integer([:positive])
    type = "oldpage_#{n}"
    title = %{"name" => "title", "title" => "Title", "type" => "string"}

    name = %{"name" => "name", "title" => "Name", "type" => "string"}
    row = %{"type" => "composite", "name" => "row", "title" => "Row", "fields" => [name]}

    schema!(type, [
      title,
      %{"name" => "rows", "title" => "Rows", "type" => "arrayOf", "of" => row},
      %{"name" => "canvas", "title" => "Canvas", "type" => "richText", "editor" => "blocks"},
      %{"name" => "last", "title" => "Last", "type" => "string"}
    ])

    schema!("paper", [title])
    schema!("sheet", [title])

    words = fn text ->
      %{"id" => "p1", "type" => "paragraph", "content" => [%{"type" => "text", "value" => text}]}
    end

    form = %{
      "rows" => [%{"_type" => "row", "_key" => "a", "name" => "First"}],
      "canvas" => %{"blocks" => [words.("Canvas words")]},
      "last" => "The last field"
    }

    cells = %{"A1" => %{"v" => "Sheet words"}}
    sheet = %{"tabs" => [%{"name" => "Data", "cells" => cells}]}

    for {doc_type, id, content} <- [
          {type, "form-#{n}", form},
          {type, "canvas-#{n}", form},
          {"sheet", "sheet-#{n}", sheet}
        ] do
      attrs = %{"doc_id" => "drafts." <> id, "title" => "T0", "content" => content}
      {:ok, _} = Content.upsert_document(doc_type, attrs, @dataset)
    end

    {:ok, _} =
      Content.upsert_paper(
        Barkpark.LabelFixtures.paper_attrs(%{
          slug: "paper-#{n}",
          dataset: @dataset,
          title: "T0",
          blocks: [words.("Paper words")]
        })
      )

    server = start_supervised!({Bandit, plug: @endpoint, ip: {127, 0, 0, 1}, port: 0})
    assert {:ok, {_, port}} = ThousandIsland.listener_info(server)

    browser =
      Port.open({:spawn_executable, System.find_executable("node")}, [
        {:line, 1_000_000},
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: [Path.expand("../../../support/old_page_browser.mjs", __DIR__)]
      ])

    page = fn type, id, words ->
      path = scoped_studio("/d/#{@dataset}/studio/_desk/#{type};#{id}")
      %{path: path, type: type, id: id, words: words}
    end

    plan = %{
      origin: "http://localhost:#{port}",
      cookies: cookies(),
      form: page.(type, "form-#{n}", nil),
      others: [
        page.(type, "canvas-#{n}", "Canvas words"),
        page.("paper", "paper-#{n}", "Paper words"),
        page.("sheet", "sheet-#{n}", nil)
      ]
    }

    try do
      assert Port.command(browser, Jason.encode!(plan) <> "\n")
      assert answer(browser) == []
    after
      if Port.info(browser), do: Port.close(browser)

      for {_, pid, _, _} <- Barkpark.SheetsSessionTestHelpers.session_children(),
          is_pid(pid),
          do: GenServer.stop(pid)
    end
  end

  defp schema!(name, fields) do
    attrs = %{"name" => name, "title" => name, "visibility" => "public", "fields" => fields}
    {:ok, _} = Content.upsert_schema(attrs, @dataset)
  end

  # The browser asks one thing per line that starts with "@@" and waits for the
  # answer. Its other lines are for the reader of the log.
  defp answer(browser, part \\ "") do
    receive do
      {^browser, {:data, {:noeol, text}}} ->
        answer(browser, part <> text)

      {^browser, {:data, {:eol, text}}} ->
        case part <> text do
          "@@" <> json ->
            case Jason.decode!(json) do
              %{"ask" => "done", "wrong" => wrong} ->
                wrong

              ask ->
                assert Port.command(browser, Jason.encode!(reply(ask)) <> "\n")
                answer(browser)
            end

          line ->
            IO.puts(line)
            answer(browser)
        end

      {^browser, {:exit_status, status}} ->
        flunk("The browser script ended (#{status})")
    after
      60_000 -> flunk("The browser script went quiet")
    end
  end

  # The line is about to go, or the page: when no page reads.
  defp reply(%{"ask" => "quiet"}), do: quiet()

  defp reply(%{"ask" => "server", "version" => version}) do
    if version == "next",
      do: Application.put_env(:barkpark, OldPage, :next),
      else: Application.delete_env(:barkpark, OldPage)

    "ok"
  end

  defp reply(%{"ask" => "stored", "type" => type, "id" => id}) do
    {doc, _, _} = Content.fetch_doc_with_draft(type, id, @dataset)
    %{title: doc.title, content: doc.content}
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
    raw = "old-page-" <> Ecto.UUID.generate()
    workspace_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "old page", @dataset, ~w(read write admin), workspace_id)
    signed_in = post(scoped_conn(), "/login", %{"token" => raw})
    assert redirected_to(signed_in, 302)
    fetch_cookies(recycle_scoped(signed_in)).req_cookies
  end
end
