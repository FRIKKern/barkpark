defmodule BarkparkWeb.Studio.RichTextUndoBrowserTest do
  @moduledoc """
  task-b053fb1c828b5f2c, in Chrome: a custom block deleted with the keyboard
  is stored as removed by the autosave, and the browser's own undo after that
  brings the same block back, in the editor and in storage.
  """
  use BarkparkWeb.ConnCase, async: false

  import BarkparkWeb.ObjectRichText
  import BarkparkWeb.RichTextRemoval

  alias Barkpark.{Auth, Tenancy}

  setup %{conn: conn}, do: {:ok, setup_places(conn)}

  unless System.get_env("BP_STUDIO_BROWSER_TEST") == "1" do
    @moduletag skip: "Set BP_STUDIO_BROWSER_TEST=1 and install Playwright to run the browser test"
  end

  for place <- [:plain, :object] do
    @place place

    @tag :studio_browser
    test "#{place}: delete with a key, autosave, undo with a key", c do
      value = [block("k1", "one"), pic("p1"), block("k2", "two")]
      put_content(c, value)

      server = start_supervised!({Bandit, plug: @endpoint, ip: {127, 0, 0, 1}, port: 0})
      assert {:ok, {_, port}} = ThousandIsland.listener_info(server)
      script = Path.expand("../../../support/rich_text_undo_browser.mjs", __DIR__)

      browser =
        Port.open({:spawn_executable, System.find_executable("node")}, [
          :binary,
          :exit_status,
          :stderr_to_stdout,
          args: [script, "http://localhost:#{port}", page_url(c, :desk), name(@place)]
        ])

      try do
        assert Port.command(browser, Jason.encode!(cookies()) <> "\n")
        said(browser, "deleted")
        assert stores(c, @place, ["k1", "k2"]), inspect(value(c, @place))

        assert Port.command(browser, "undo\n")
        said(browser, "undone")
        assert stores(c, @place, ["k1", "p1", "k2"]), inspect(value(c, @place))
        assert value(c, @place) == value

        assert Port.command(browser, "done\n")
        said(browser, "closed")
      after
        if Port.info(browser), do: Port.close(browser)
      end
    end
  end

  defp cookies do
    raw = "rich-text-undo-" <> Ecto.UUID.generate()
    workspace_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "undo", "production", ~w(read write), workspace_id)
    signed_in = post(scoped_conn(), "/login", %{"token" => raw})
    assert redirected_to(signed_in, 302)
    fetch_cookies(recycle_scoped(signed_in)).req_cookies
  end

  # The autosave waits half a second after the last change.
  defp stores(c, place, keys),
    do: Enum.any?(1..5, fn _ -> eventually(fn -> keys(value(c, place)) == keys end) end)

  defp said(browser, word, output \\ "") do
    receive do
      {^browser, {:data, data}} ->
        output = output <> data
        unless String.contains?(output, word <> "\n"), do: said(browser, word, output)

      {^browser, {:exit_status, status}} ->
        flunk("The browser script ended (#{status}) before #{word}: #{output}")
    after
      30_000 -> flunk("The browser script never said #{word}: #{output}")
    end
  end
end
