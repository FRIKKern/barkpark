defmodule BarkparkWeb.Studio.DeskHistoryRevisionTest do
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  alias Barkpark.Content

  @dataset "production"

  setup %{conn: conn} do
    conn = with_default_workspace_admin(conn, @dataset)
    type = "note_#{System.unique_integer([:positive])}"
    id = "orchard"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Notes",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    {:ok, _} = Content.create_document(type, %{"doc_id" => id, "title" => "Spring"}, @dataset)
    {:ok, _} = Content.publish_document(id, type, @dataset)

    {:ok, _} =
      Content.upsert_document(
        type,
        %{"doc_id" => Content.draft_id(id), "title" => "Summer"},
        @dataset
      )

    rev =
      Enum.find(Content.list_revisions(id, type, @dataset, limit: 10), &(&1.action == "publish"))

    path = scoped_studio("/d/#{@dataset}/studio/_desk/#{type};#{id}")
    history = path <> ",changesInspectorTab=history,inspect=sanity%2Fstructure%2Fhistory"
    revision = history <> ",rev=#{rev.id}"
    row = ~s([data-desk-revision="#{rev.id}"])
    %{conn: conn, history: history, revision: revision, row: row, type: type, id: id}
  end

  test "a revision has a way back to History, including after a reload", %{
    conn: conn,
    history: history,
    revision: revision,
    row: row
  } do
    back = "button[data-desk-revision-back]"

    {:ok, view, _} = live(conn, history)
    render_async(view, 5_000)
    refute has_element?(view, back)
    render_click(element(view, row))
    assert_patch(view, revision)

    {:ok, reloaded, _} = live(conn, revision)

    for page <- [view, reloaded] do
      render_async(page, 5_000)

      assert has_element?(
               page,
               ~s([data-desk-revision-form] fieldset[disabled] input[value="Spring"])
             )

      assert has_element?(page, "[data-desk-revision-footer]", "Revision from")
      assert has_element?(page, back, "History")
      refute has_element?(page, back <> "[phx-mounted]")

      render_click(element(page, back))
      assert_patch(page, history)
      render_async(page, 5_000)
      assert has_element?(page, row)
      assert has_element?(page, ~s(#editor-form input[value="Summer"]))
      refute has_element?(page, back)
      refute has_element?(page, "[data-desk-revision-footer]")
    end
  end

  test "deleting the document elsewhere removes the revision's History button and footer", ctx do
    {:ok, view, _} = live(ctx.conn, ctx.revision)
    render_async(view, 5_000)
    assert has_element?(view, "[data-desk-revision-back]", "History")
    assert has_element?(view, "[data-desk-revision-footer]")

    {:ok, _} = Content.delete_document(ctx.id, ctx.type, @dataset)
    send(view.pid, {:document_changed, %{type: ctx.type, doc_id: ctx.id, mutation: "delete"}})

    assert has_element?(view, "[data-desk-edit-gone]", "This document has been deleted.")
    refute has_element?(view, "[data-desk-revision-footer]")
    refute has_element?(view, "[data-desk-revision-back]")
  end

  unless System.get_env("BP_STUDIO_BROWSER_TEST") == "1" do
    @tag skip: "Set BP_STUDIO_BROWSER_TEST=1 and install Playwright"
  end

  @tag :studio_browser
  test "a late revision respects focus and resizing follows the visible control", %{
    conn: conn,
    history: history,
    row: row
  } do
    server = start_supervised!({Bandit, plug: @endpoint, ip: {127, 0, 0, 1}, port: 0})
    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    signed_in = post(scoped_conn(), "/login", %{"token" => get_session(conn, "api_token")})
    cookies = fetch_cookies(recycle_scoped(signed_in)).req_cookies
    page = %{origin: "http://localhost:#{port}", history: history, row: row, cookies: cookies}

    script = ~S"""
    import { resolvePlaywright } from "../scripts/studio-desk-measure.mjs";
    import { createInterface } from "node:readline";
    const lines = createInterface({ input: process.stdin });
    const { origin, history, cookies, row } = JSON.parse((await lines[Symbol.asyncIterator]().next()).value);
    lines.close();
    const browser = await resolvePlaywright().pw.chromium.launch();
    const page = await browser.newPage({ viewport: { width: 390, height: 844 } });
    page.setDefaultTimeout(6000);
    await page.context().addCookies(Object.entries(cookies).map(([name, value]) => ({ name, value, url: origin })));
    // Hold replies until focus has moved off the chosen row.
    await page.addInitScript(() => {
      window.WebSocket = class extends WebSocket {
        set onmessage(fn) {
          super.onmessage = e => window.hold ? window.hold.push(() => fn.call(this, e)) : fn.call(this, e);
        }
      };
    });
    const back = "[data-desk-revision-back]";
    const actions = '.dk-edit .pane-header button[id$="-actions-button"]';
    const size = width => page.setViewportSize({ width, height: 844 });
    async function open() {
      await page.goto(origin + history);
      await page.waitForSelector("[data-phx-main].phx-connected");
      await page.waitForFunction(() => !!window.BarkparkDeskRevisionFocus);
      await page.locator(row).focus();
    }
    async function focused(selector) {
      await page.waitForSelector(selector);
      await page.evaluate(() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done))));
      return page.locator(selector).evaluate(el => el === document.activeElement);
    }
    await open();
    await page.evaluate(() => { window.hold = []; });
    await page.keyboard.press("Enter");
    await page.locator(actions).focus();
    await page.evaluate(() => { const held = window.hold; window.hold = null; held.forEach(run => run()); });
    await page.waitForSelector(back);
    const late = await focused(actions);

    await size(1280);
    await open();
    await page.keyboard.press("Enter");
    const wide = await focused(row + '[aria-current=true]');
    await size(390);
    const narrow = await focused(back);
    await page.locator(back).focus();
    await size(1280);
    const again = await focused(row);

    await size(390);
    await open();
    await page.keyboard.press("Enter");
    const selected = await focused(back);
    await page.locator(back).press("Enter");
    const returned = await focused('.history [role="tab"][aria-selected="true"]');
    await browser.close();
    console.log(JSON.stringify({ late, wide, narrow, again, selected, returned }));
    """

    browser =
      Port.open({:spawn_executable, System.find_executable("node")}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: ["--input-type=module", "-e", script]
      ])

    Port.command(browser, Jason.encode!(page) <> "\n")

    assert browser_result(browser, "") == %{
             "late" => true,
             "wide" => true,
             "narrow" => true,
             "again" => true,
             "selected" => true,
             "returned" => true
           }
  end

  defp browser_result(browser, output) do
    receive do
      {^browser, {:data, data}} -> browser_result(browser, output <> data)
      {^browser, {:exit_status, 0}} -> Jason.decode!(output)
      {^browser, {:exit_status, status}} -> flunk("Browser exited (#{status}): #{output}")
    after
      45_000 -> flunk("Browser timed out")
    end
  end
end
