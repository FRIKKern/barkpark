defmodule BarkparkWeb.Studio.EditorSessionBrowserTest do
  @moduledoc """
  task-39a0fec32d005c71, in Chrome: an editor's whole session on the desk.
  They write in a hurry, paste, undo, move rows, lose the connection, share a
  document and publish. After each step what the page shows is what is stored,
  and nothing else in the document has changed.

  The steps are in `test/support/editor_session_browser.mjs`. This module owns
  what the browser cannot do itself: it makes the documents, says what is
  stored, and takes the server away and brings it back.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, Tenancy}

  @dataset "production"

  unless System.get_env("BP_STUDIO_BROWSER_TEST") == "1" do
    @moduletag skip: "Set BP_STUDIO_BROWSER_TEST=1 and install Playwright to run the browser test"
  end

  @tag :studio_browser
  @tag timeout: 480_000
  test "what an editor writes in a session is stored, or they are told" do
    type = "session_#{System.unique_integer([:positive])}"
    {:ok, _} = Content.upsert_schema(schema(type), @dataset)

    port = serve(0)

    browser =
      Port.open({:spawn_executable, System.find_executable("node")}, [
        {:line, 1_000_000},
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: [Path.expand("../../../support/editor_session_browser.mjs", __DIR__)]
      ])

    try do
      start = %{
        origin: "http://localhost:#{port}",
        desk: scoped_studio("/d/#{@dataset}/studio/_desk/#{type}")
      }

      assert Port.command(browser, Jason.encode!(start) <> "\n")
      assert answer(browser, %{type: type, port: port}) == []
    after
      if Port.info(browser), do: Port.close(browser)
    end
  end

  # The browser asks one thing per line that starts with "@@" and waits for
  # the answer. Its other lines are for the reader of the log.
  defp answer(browser, ctx, part \\ "") do
    receive do
      {^browser, {:data, {:noeol, text}}} ->
        answer(browser, ctx, part <> text)

      {^browser, {:data, {:eol, text}}} ->
        case part <> text do
          "@@" <> json ->
            case Jason.decode!(json) do
              %{"ask" => "done", "failed" => failed} ->
                failed

              ask ->
                assert Port.command(browser, Jason.encode!(do_ask(ask, ctx)) <> "\n")
                answer(browser, ctx)
            end

          line ->
            IO.puts(line)
            answer(browser, ctx)
        end

      {^browser, {:exit_status, status}} ->
        flunk("The browser script ended (#{status})")
    after
      90_000 -> flunk("The browser script went quiet")
    end
  end

  defp do_ask(%{"ask" => "new", "id" => id, "title" => title, "content" => content}, ctx) do
    attrs = %{"doc_id" => id, "title" => title, "content" => content}
    {:ok, _} = Content.create_document(ctx.type, attrs, @dataset)
    "ok"
  end

  defp do_ask(%{"ask" => "stored", "id" => id}, ctx) do
    %{draft: row("drafts." <> id, ctx.type), published: row(id, ctx.type)}
  end

  defp do_ask(%{"ask" => "login"}, _ctx) do
    raw = "editor-session-" <> Ecto.UUID.generate()
    workspace_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "session", @dataset, ~w(read write admin), workspace_id)
    signed_in = post(scoped_conn(), "/login", %{"token" => raw})
    assert redirected_to(signed_in, 302)
    fetch_cookies(recycle_scoped(signed_in)).req_cookies
  end

  defp do_ask(%{"ask" => "down"}, _ctx) do
    stop_supervised(:session_server)
    "ok"
  end

  defp do_ask(%{"ask" => "up"}, ctx) do
    stop_supervised(:session_server)
    assert serve(ctx.port) == ctx.port
    "ok"
  end

  defp serve(port) do
    server =
      start_supervised!(
        {Bandit,
         plug: @endpoint,
         ip: {127, 0, 0, 1},
         port: port,
         thousand_island_options: [shutdown_timeout: 200]},
        id: :session_server
      )

    assert {:ok, {_, port}} = ThousandIsland.listener_info(server)
    port
  end

  defp row(id, type) do
    case Content.get_document(id, type, @dataset) do
      {:ok, doc} -> %{title: doc.title, content: doc.content}
      _ -> nil
    end
  end

  defp schema(type) do
    field = fn name, type -> %{"name" => name, "title" => name, "type" => type} end

    %{
      "name" => type,
      "title" => "Session",
      "visibility" => "public",
      "fields" => [
        field.("title", "string"),
        field.("intro", "text"),
        Map.put(field.("kind", "select"), "options", ["news", "feature", "review"]),
        Map.put(field.("main", "composite"), "fields", [
          field.("kicker", "string"),
          field.("text", "richText")
        ]),
        Map.put(field.("tags", "arrayOf"), "of", %{"type" => "string"}),
        Map.put(field.("rows", "arrayOf"), "of", [
          %{
            "type" => "composite",
            "name" => "row",
            "title" => "Row",
            "fields" => [field.("heading", "string"), field.("text", "richText")]
          }
        ]),
        Map.merge(field.("ingress", "localizedText"), %{
          "languages" => ["nob", "eng"],
          "format" => "plain"
        })
      ]
    }
  end
end
