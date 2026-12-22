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

  # The object's block is last. The plain field's is between two paragraphs,
  # which Chrome joins as it deletes the block and splits again on undo.
  @layouts [object: [:one, :two, :p1], plain: [:one, :p1, :two]]

  @tag :studio_browser
  test "delete with a key, autosave, undo with a key: the same block is back", c do
    blocks = %{one: block("k1", "one"), two: block("k2", "two"), p1: pic("p1")}
    values = for {place, layout} <- @layouts, do: {place, Enum.map(layout, &blocks[&1])}
    put_content(c, [])

    b_saves(c, fn content ->
      Enum.reduce(values, content, fn {place, value}, acc -> put_at(acc, path(place), value) end)
    end)

    server = start_supervised!({Bandit, plug: @endpoint, ip: {127, 0, 0, 1}, port: 0})
    assert {:ok, {_, port}} = ThousandIsland.listener_info(server)
    script = Path.expand("../../../support/rich_text_undo_browser.mjs", __DIR__)
    names = Enum.map(@layouts, fn {place, _} -> name(place) end)

    browser =
      Port.open({:spawn_executable, System.find_executable("node")}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: [script, "http://localhost:#{port}", page_url(c, :desk) | names]
      ])

    try do
      assert Port.command(browser, Jason.encode!(cookies()) <> "\n")

      for {place, value} <- values do
        said(browser, "deleted #{name(place)}")
        assert stores(c, place, &(pic("p1") not in &1)), inspect(value(c, place))

        assert Port.command(browser, "undo\n")
        said(browser, "undone #{name(place)}")
        assert stores(c, place, &(drawn(&1) == drawn(value))), inspect(value(c, place))
        assert Port.command(browser, "next\n")
      end

      said(browser, "closed")
    after
      if Port.info(browser), do: Port.close(browser)
    end
  end

  # The custom block whole, the paragraphs by their words, in order.
  defp drawn(value), do: Enum.map(value, &if(&1["_type"] == "pic", do: &1, else: words([&1])))

  defp cookies do
    raw = "rich-text-undo-" <> Ecto.UUID.generate()
    workspace_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "undo", "production", ~w(read write), workspace_id)
    signed_in = post(scoped_conn(), "/login", %{"token" => raw})
    assert redirected_to(signed_in, 302)
    fetch_cookies(recycle_scoped(signed_in)).req_cookies
  end

  # The autosave waits half a second after the last change.
  defp stores(c, place, ok?),
    do: Enum.any?(1..5, fn _ -> eventually(fn -> ok?.(value(c, place)) end) end)

  defp said(browser, words, output \\ "") do
    receive do
      {^browser, {:data, data}} ->
        output = output <> data
        unless output =~ words, do: said(browser, words, output)

      {^browser, {:exit_status, status}} ->
        flunk("The browser script ended (#{status}) before #{words}: #{output}")
    after
      45_000 -> flunk("The browser script never said #{words}: #{output}")
    end
  end
end
