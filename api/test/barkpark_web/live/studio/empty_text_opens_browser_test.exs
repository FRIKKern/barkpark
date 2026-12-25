defmodule BarkparkWeb.Studio.EmptyTextOpensBrowserTest do
  @moduledoc """
  task-e3b226e2f1f90700, in Chrome: all of a rich text deleted, the save waited
  for, and words typed again, at once and after a reload. What Chrome leaves in
  an emptied text, and where the caret is after the save, are its own. With
  `:canonical_shape_writes` on, and off as Barkpark ships.
  """
  use BarkparkWeb.ConnCase, async: false

  import BarkparkWeb.EditorDay, only: [day: 2, dataset: 0]
  import BarkparkWeb.ObjectRichText, only: [eventually: 1, words: 1]

  alias Barkpark.Content
  alias Barkpark.Content.PortableText

  unless System.get_env("BP_STUDIO_BROWSER_TEST") == "1" do
    @moduletag skip: "Set BP_STUDIO_BROWSER_TEST=1 and install Playwright to run the browser test"
  end

  @story %{"name" => "story", "title" => "Story", "type" => "richText"}

  setup do
    before = Application.get_env(:barkpark, :canonical_shape_writes)
    on_exit(fn -> Application.put_env(:barkpark, :canonical_shape_writes, before) end)
  end

  for writes <- [true, false] do
    @writes writes

    @tag :studio_browser
    @tag timeout: 120_000
    test "canonical writes #{writes}: a text emptied can be written in again, at once and after a reload" do
      Application.put_env(:barkpark, :canonical_shape_writes, @writes)
      empty_and_write_again()
    end
  end

  defp empty_and_write_again do
    title = %{"name" => "title", "title" => "Title", "type" => "string"}

    object = %{
      "name" => "object",
      "title" => "Object",
      "type" => "composite",
      "fields" => [@story]
    }

    hello = PortableText.from_html("<p>Hello there</p><p>And more</p>")
    c = day([title, @story, object], %{"story" => hello, "object" => %{"story" => hello}})

    server = start_supervised!({Bandit, plug: @endpoint, ip: {127, 0, 0, 1}, port: 0})
    assert {:ok, {_, port}} = ThousandIsland.listener_info(server)

    browser =
      Port.open({:spawn_executable, System.find_executable("node")}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: [Path.expand("../../../support/empty_text_browser.mjs", __DIR__)]
      ])

    signed_in = post(scoped_conn(), "/login", %{"token" => c.token})
    assert redirected_to(signed_in, 302)

    plan = %{
      origin: "http://localhost:#{port}",
      cookies: fetch_cookies(recycle_scoped(signed_in)).req_cookies,
      path: scoped_studio("/d/#{dataset()}/studio/_desk/#{c.type};#{c.id}"),
      names: ["doc[story]", "doc[object].story"]
    }

    try do
      assert Port.command(browser, Jason.encode!(plan) <> "\n")

      for path <- [["story"], ["object", "story"]],
          want <- [[], ["Again"], [], ["Anew"]] do
        page = said(browser, "look\n")
        # `[]`, or no value where Chrome leaves nothing at all.
        stored = fn -> words(get_in(content(c), path)) || [] end
        landed? = Enum.any?(1..3, fn _ -> eventually(fn -> stored.() == want end) end)
        assert landed?, "#{inspect(stored.())}\n#{page}"
        assert Port.command(browser, "go\n")
      end

      said(browser, "closed\n")
    after
      if Port.info(browser), do: Port.close(browser)
    end
  end

  defp content(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, dataset())
    doc.content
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
