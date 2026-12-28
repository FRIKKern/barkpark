defmodule BarkparkWeb.Studio.DeskRowDialogBrowserTest do
  @moduledoc """
  The dialog a row of objects opens in, in the desk, in Chrome: it stays while
  the person is in it, every way out of it works, also with a search open, and
  another field can be written in afterwards.

  `desk_drawn_while_waiting_browser_test.exs` has the case where it did not.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, Tenancy}

  @dataset "production"

  unless System.get_env("BP_STUDIO_BROWSER_TEST") == "1" do
    @moduletag skip: "Set BP_STUDIO_BROWSER_TEST=1 and install Playwright to run the browser test"
  end

  @moduletag timeout: 120_000, ownership_timeout: 120_000

  @tag :studio_browser
  test "it stays, and it can be left" do
    type = "rowdialog_#{System.unique_integer([:positive])}"
    id = "#{type}-doc"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Row dialog",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "other", "title" => "Other", "type" => "string"},
            %{
              "name" => "rows",
              "title" => "Rows",
              "type" => "arrayOf",
              "of" => %{
                "type" => "composite",
                "fields" => [
                  %{"name" => "name", "title" => "Name", "type" => "string"},
                  %{"name" => "ref", "title" => "Ref", "type" => "reference", "refType" => type}
                ]
              }
            }
          ]
        },
        @dataset
      )

    ref = %{"_type" => "reference", "_ref" => "#{type}-target"}
    rows = [%{"_key" => "a", "name" => "First", "ref" => ref}]

    for {doc, content} <- [
          {"#{type}-target", %{}},
          {id, %{"other" => "before", "rows" => rows}}
        ] do
      attrs = %{"doc_id" => "drafts." <> doc, "title" => "Row dialog", "content" => content}
      {:ok, _} = Content.upsert_document(type, attrs, @dataset, source: :api)
    end

    raw = "rowdialog-" <> Ecto.UUID.generate()
    workspace_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "row dialog", @dataset, ~w(read write), workspace_id)
    server = start_supervised!({Bandit, plug: @endpoint, ip: {127, 0, 0, 1}, port: 0})
    assert {:ok, {_, port}} = ThousandIsland.listener_info(server)

    signed_in = post(scoped_conn(), "/login", %{"token" => raw})
    assert redirected_to(signed_in, 302)

    browser =
      Port.open({:spawn_executable, System.find_executable("node")}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: [Path.expand("../../../support/desk_row_dialog_browser.mjs", __DIR__)]
      ])

    page = %{
      origin: "http://localhost:#{port}",
      path: scoped_studio("/d/#{@dataset}/studio/_desk/#{type};#{id}"),
      cookies: fetch_cookies(recycle_scoped(signed_in)).req_cookies
    }

    Port.command(browser, Jason.encode!(page) <> "\n")
    said = heard(browser, "")

    for {what, [_ | _] = wrong} <- said,
        do: IO.puts("\n== #{what}\n  " <> Enum.join(wrong, "\n  "))

    {doc, _, _} = Content.fetch_doc_with_draft(type, id, @dataset)
    IO.puts("\nstored at the end: #{Jason.encode!(Map.take(doc.content, ~w(rows other)))}")
    assert for({what, [_ | _]} <- said, do: what) == []
    assert map_size(said) == 7
    last = "a word, a pause while it is saved, another word, closed with the cross"
    assert [%{"name" => "one word and another"}] = doc.content["rows"]
    assert doc.content["other"] == "after: #{last}"
  end

  defp heard(browser, output) do
    receive do
      {^browser, {:data, data}} ->
        output = output <> data

        if String.ends_with?(output, "leaves\n") do
          BarkparkWeb.QuietPages.wait()
          Port.command(browser, "go\n")
          heard(browser, String.replace_suffix(output, "leaves\n", ""))
        else
          heard(browser, output)
        end

      {^browser, {:exit_status, 0}} ->
        output |> String.trim() |> Jason.decode!()

      {^browser, {:exit_status, status}} ->
        flunk("The browser script ended (#{status}): #{output}")
    after
      100_000 -> flunk("The browser script went quiet: #{output}")
    end
  end
end
