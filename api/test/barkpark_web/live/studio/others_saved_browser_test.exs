defmodule BarkparkWeb.Studio.OthersSavedBrowserTest do
  @moduledoc """
  The line that says that somebody else has saved the open document, in Chrome:
  it waits until a box is in use, and comes without taking the focus or moving the
  form. It can be reached by keyboard, the text can be copied, the browser may
  refuse. The cross takes it away for five minutes, and Reload opens the page
  anew, with the words written just before it. In the desk and the classic view,
  on a wide page and a phone, light and dark. The steps are in
  `test/support/others_saved_browser.mjs`.
  """
  use BarkparkWeb.ConnCase, async: false

  import BarkparkWeb.ObjectRichText, only: [block: 2]

  alias Barkpark.{Auth, Content, Tenancy}
  alias Barkpark.Content.CallerContext

  @dataset "production"

  unless System.get_env("BP_STUDIO_BROWSER_TEST") == "1" do
    @moduletag skip: "Set BP_STUDIO_BROWSER_TEST=1 and install Playwright to run the browser test"
  end

  @moduletag timeout: 180_000, ownership_timeout: 180_000

  @tag :studio_browser
  test "it comes when a box is in use, goes with the cross, and Reload opens the page anew" do
    n = System.unique_integer([:positive])
    type = "others_saved_#{n}"

    field = fn name, type ->
      %{"name" => name, "title" => String.capitalize(name), "type" => type}
    end

    row = %{
      "type" => "composite",
      "name" => "row",
      "title" => "Row",
      "fields" => [field.("name", "string")]
    }

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Note",
          "visibility" => "public",
          "fields" => [
            field.("title", "string"),
            field.("note", "text"),
            field.("body", "richText"),
            Map.put(field.("rows", "arrayOf"), "of", row),
            # Not text of the person's: not copied.
            field.("day", "date"),
            field.("last", "string")
          ]
        },
        @dataset
      )

    for view <- ["desk", "classic"], size <- ["wide", "phone"] do
      {:ok, _} =
        Content.upsert_document(
          type,
          %{
            "doc_id" => "drafts.#{view}-#{size}-#{n}",
            "title" => "T0",
            "content" => content("one")
          },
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
        args: [Path.expand("../../../support/others_saved_browser.mjs", __DIR__)]
      ])

    pages =
      for {view, path} <- [{"desk", "_desk/#{type};"}, {"classic", "#{type}/"}],
          size <- ["wide", "phone"],
          id = "#{view}-#{size}-#{n}" do
        path = scoped_studio("/d/#{@dataset}/studio/#{path}#{id}")
        %{view: view, size: size, id: id, path: path}
      end

    plan = %{origin: "http://localhost:#{port}", cookies: cookies(), pages: pages}
    other = other()

    try do
      assert Port.command(browser, Jason.encode!(plan) <> "\n")
      assert answer(browser, &reply(&1, type, other)) == []
    after
      if Port.info(browser), do: Port.close(browser)
    end
  end

  defp content(last) do
    %{
      "note" => "A note",
      "body" => [block("b1", "Words in the text")],
      "rows" => [%{"_type" => "row", "_key" => "a", "name" => "In a row"}],
      "day" => "2026-12-22",
      "last" => last
    }
  end

  # The browser asks one thing per line that starts with "@@" and waits for the
  # answer. Its other lines are for the reader of the log.
  defp answer(browser, reply, part \\ "") do
    receive do
      {^browser, {:data, {:noeol, text}}} ->
        answer(browser, reply, part <> text)

      {^browser, {:data, {:eol, text}}} ->
        case part <> text do
          "@@" <> json ->
            case Jason.decode!(json) do
              %{"ask" => "done", "wrong" => wrong} ->
                wrong

              ask ->
                assert Port.command(browser, Jason.encode!(reply.(ask)) <> "\n")
                answer(browser, reply)
            end

          line ->
            IO.puts(line)
            answer(browser, reply)
        end

      {^browser, {:exit_status, status}} ->
        flunk("The browser script ended (#{status})")
    after
      60_000 -> flunk("The browser script went quiet")
    end
  end

  # Another person saves the last field, over what is stored.
  defp reply(%{"ask" => "save", "id" => id, "last" => last}, type, other) do
    {doc, _, _} = Content.fetch_doc_with_draft(type, id, @dataset)

    attrs = %{
      "doc_id" => "drafts." <> id,
      "title" => doc.title,
      "content" => Map.put(doc.content, "last", last)
    }

    {:ok, _} = Content.upsert_document(type, attrs, @dataset, caller_context: other)
    "ok"
  end

  # The Studio pages that hold the document.
  defp reply(%{"ask" => "pages", "id" => id}, _type, _other) do
    for %{pid: pid} <- Phoenix.LiveView.Debug.list_liveviews(),
        {:ok, %{assigns: %{editor_doc: %{doc_id: doc_id}} = assigns}} <-
          [Phoenix.LiveView.Debug.socket(pid)],
        String.ends_with?(doc_id, id),
        do: %{page: inspect(pid), rejoined: assigns[:editor_rejoined?] == true}
  end

  # The page is about to be left.
  defp reply(%{"ask" => "quiet"}, _type, _other), do: BarkparkWeb.QuietPages.wait()

  defp token(name) do
    raw = "#{name}-" <> Ecto.UUID.generate()
    workspace = Tenancy.get_default_workspace().id
    {:ok, token} = Auth.create_token(raw, name, @dataset, ~w(read write admin), workspace)
    {raw, token, workspace}
  end

  defp other do
    {_, token, workspace} = token("other")
    CallerContext.from_token(token, workspace_id: workspace)
  end

  defp cookies do
    {raw, _, _} = token("me")
    signed_in = post(scoped_conn(), "/login", %{"token" => raw})
    assert redirected_to(signed_in, 302)
    fetch_cookies(recycle_scoped(signed_in)).req_cookies
  end
end
