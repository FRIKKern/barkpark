defmodule BarkparkWeb.Studio.EditorDayBrowserTest do
  @moduledoc """
  An editor's typing in Chrome, compared with what is stored. These cases are
  decided by the page itself (how Chrome writes a typed space, a pasted list,
  a paragraph in a list), so no LiveView test can settle them.
  """
  use BarkparkWeb.ConnCase, async: false
  import BarkparkWeb.EditorDay

  @body "bp-rich-text-editor .bp-rte-body"

  setup do
    fields = [
      %{"name" => "title", "type" => "string"},
      %{"name" => "intro", "type" => "text"},
      %{"name" => "body", "type" => "richText"}
    ]

    %{fields: fields}
  end

  defp in_chrome(c, steps) do
    server = start_supervised!({Bandit, plug: @endpoint, ip: {127, 0, 0, 1}, port: 0})
    {:ok, {_, port}} = ThousandIsland.listener_info(server)

    session =
      scoped_conn()
      |> post("/login", %{"token" => c.token})
      |> recycle()
      |> Plug.Conn.fetch_cookies()

    script = Path.expand("../../../support/editor_day_browser.mjs", __DIR__)
    path = scoped_studio("/d/#{dataset()}/studio/_desk/#{c.type};#{c.id}")

    browser =
      Port.open({:spawn_executable, System.find_executable("node")}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: [script, "http://localhost:#{port}", path]
      ])

    Port.command(browser, Jason.encode!(%{cookies: session.req_cookies, steps: steps}) <> "\n")
    assert {0, "done\n"} = finished(browser)
    stored(c)
  end

  defp finished(browser, out \\ "") do
    receive do
      {^browser, {:data, data}} -> finished(browser, out <> data)
      {^browser, {:exit_status, status}} -> {status, out}
    after
      60_000 -> flunk("Chrome did not finish: #{out}")
    end
  end

  defp lines(body), do: for(b <- body, do: Enum.map_join(b["children"], & &1["text"]))

  unless System.get_env("BP_STUDIO_BROWSER_TEST") == "1" do
    @moduletag skip: "Set BP_STUDIO_BROWSER_TEST=1 and install Playwright to run the browser test"
  end

  @moduletag :studio_browser

  test "a pause after a space leaves a plain space", c do
    c = day(c.fields, %{})
    steps = [["focus", @body], ["type", "Hello "], ["pause", 1500], ["type", "wide world"]]
    assert ["Hello wide world"] = lines(in_chrome(c, steps)["body"])
  end

  test "a list and paragraphs pasted from Word keep every line", c do
    c = day(c.fields, %{})
    text = "Shopping\r\n•\tMilk\r\n•\tBread\r\n\r\nSee you"

    html =
      "<html><body><p class=MsoNormal>Shopping</p><p class=MsoListParagraph>·Milk</p>" <>
        "<p class=MsoListParagraph>·Bread</p><p class=MsoNormal>See you</p></body></html>"

    body = in_chrome(c, [["focus", @body], ["paste", @body, text, html]])["body"]
    words = body |> lines() |> Enum.join("\n")
    for word <- ["Shopping", "Milk", "Bread", "See you"], do: assert(words =~ word)
    refute words =~ "MilkBread"
    refute words =~ "ShoppingMilk"
  end

  test "a table pasted from a sheet keeps its cells apart", c do
    c = day(c.fields, %{})
    text = "Name\tPrice\nTea\t30"
    html = "<table><tr><td>Name</td><td>Price</td></tr><tr><td>Tea</td><td>30</td></tr></table>"
    words = in_chrome(c, [["focus", @body], ["paste", @body, text, html]])["body"] |> lines()
    refute Enum.join(words, "\n") =~ "NamePrice"
    refute Enum.join(words, "\n") =~ "Price" <> "Tea"
  end

  test "Paragraph pressed in a list item keeps the words and leaves the other items", c do
    item = fn k, t ->
      %{
        "_type" => "block",
        "_key" => k,
        "style" => "normal",
        "listItem" => "bullet",
        "level" => 1,
        "markDefs" => [],
        "children" => [%{"_type" => "span", "_key" => k <> "s", "text" => t, "marks" => []}]
      }
    end

    c = day(c.fields, %{"body" => [item.("a", "One"), item.("b", "Two")]})
    steps = [["end", @body], ["click", ~s([data-cmd="formatBlock"][data-arg="p"])], ["type", "!"]]
    body = in_chrome(c, steps)["body"]
    assert ["One", "Two!"] = lines(body)
    assert %{"_key" => "a", "listItem" => "bullet"} = hd(body)
  end

  test "an undo with Mod+Z in the rich text takes back the last words only", c do
    c = day(c.fields, %{})

    steps = [
      ["focus", @body],
      ["type", "First words"],
      ["pause", 1500],
      ["press", "Enter"],
      ["type", "Second"],
      ["pause", 1500],
      ["press", "ControlOrMeta+z"]
    ]

    assert "First words" = in_chrome(c, steps)["body"] |> lines() |> hd()
  end
end
