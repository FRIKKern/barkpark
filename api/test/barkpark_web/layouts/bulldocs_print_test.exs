defmodule BarkparkWeb.Layouts.BulldocsPrintTest do
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias BarkparkWeb.{PaperPresence, Presence}

  @long_word String.duplicate("x", 240)
  @plain "PlainStart #{@long_word} PlainEnd"
  @tab "TabStart #{@long_word} TabEnd"

  defp open_paper(conn) do
    Barkpark.TenancyFixtures.ensure_default_scope!()
    slug = "print-#{System.unique_integer([:positive])}"

    blocks = [
      %{"id" => "title", "type" => "heading", "level" => 1, "text" => "Harbour notes"},
      %{
        "id" => "body",
        "type" => "paragraph",
        "content" => [%{"type" => "text", "value" => "The tide turns at noon."}]
      },
      %{"id" => "plain", "type" => "code", "value" => @plain},
      %{
        "id" => "tabs",
        "type" => "code-tabs",
        "tabs" => [
          %{"label" => "Shell", "language" => "sh", "value" => @tab},
          %{"label" => "Golang", "language" => "go", "value" => "InactiveCode"}
        ]
      },
      %{
        "id" => "systems",
        "type" => "tabs",
        "tabs" => [
          %{"label" => "macOS", "blocks" => [tab_text("mac", "InactivePanel")]},
          %{"label" => "Windows", "blocks" => [tab_text("win", "Moor with the winch.")]}
        ]
      },
      %{"id" => "clip", "type" => "video", "src" => "/media/tide.mp4", "loop" => true},
      %{
        "id" => "notes",
        "type" => "footnote",
        "notes" => [%{"id" => "kilde", "text" => "Harbour log"}]
      }
    ]

    {:ok, paper} =
      Barkpark.Content.upsert_paper(
        Barkpark.LabelFixtures.paper_attrs(%{
          "slug" => slug,
          "title" => "Harbour notes",
          "style" => "article",
          "source_doc" => "/specs/harbour.md",
          "blocks" => blocks
        })
      )

    reader = %{kind: "user", id: "visitor", label: "Mira Testreader"}
    topic = PaperPresence.topic(paper.workspace_id, paper.project_id, "production", slug)

    {:ok, _} =
      Presence.track(self(), topic, PaperPresence.key(reader), PaperPresence.meta(reader))

    {:ok, page, _} = live(with_default_workspace_admin(conn, "production"), "/papers/#{slug}")
    assert has_element?(page, "#paper-presence", reader.label)
    assert has_element?(page, "#paper-action-bar")
    page
  end

  defp tab_text(id, text) do
    %{"id" => id, "type" => "paragraph", "content" => [%{"type" => "text", "value" => text}]}
  end

  defp layout(content) do
    render_component(&BarkparkWeb.Layouts.bulldocs/1, %{
      inner_content: {:safe, content},
      page_title: "Paper",
      conn: nil,
      csp_nonce: "test-nonce"
    })
  end

  # Keep the print rules covered in the regular suite without a browser.
  defp print_css do
    Regex.scan(~r/@media print\s+\{(?:[^{}]|\{[^{}]+\})+\}/, layout(""))
    |> Enum.map_join("\n", &hd/1)
  end

  test "print restores the article hidden by either alternate view" do
    css = print_css()

    for mode <- ["bp-email", "bp-tui"] do
      selector = Regex.escape("body.#{mode} .bp-paper-article:has(> #paper-body)")
      assert css =~ ~r/#{selector}[^{]+\{[^}]+display:\s+block;/
    end
  end

  test "print hides the article's siblings only while reading" do
    css = print_css()
    selector = Regex.escape(".bp-paper-article:has(> #paper-body) > :not(#paper-body)")
    assert css =~ ~r/#{selector}[^{]*\{[^}]*display: none !important/
  end

  test "print keeps the open tab's name and hides every other button", %{conn: conn} do
    article = ".bp-paper-article > #paper-body"

    hidden =
      ~r/([^{}]+)\{[^{}]*display: none !important/
      |> Regex.scan(print_css(), capture: :all_but_first)
      |> Enum.join()

    open_tab = ~s([role="tab"][aria-selected="true"])
    assert hidden =~ "#{article} :is(button:not(#{open_tab}),"
    refute hidden =~ "tablist"
    refute hidden =~ "tabs__"

    page = open_paper(conn)

    for {block, open, closed} <- [
          {"bp-code-tabs", "Shell", "Golang"},
          {"bp-tabs", "macOS", "Windows"}
        ] do
      tab = "#paper-body .#{block}__strip > button.#{block}__tab"
      assert has_element?(page, tab <> open_tab, open)
      assert has_element?(page, tab <> ~s([role="tab"][aria-selected="false"]), closed)
    end
  end

  test "printed code overrides the renderer's inline scrolling and preserves line breaks" do
    code_rule = ~r/\.bp-paper-article > #paper-body \.bp-codeblock\s+\{([^}]+)\}/
    assert [_, rule] = Regex.run(code_rule, print_css())
    assert rule =~ "white-space: pre-wrap !important"
    assert rule =~ "overflow-x: visible !important"
    assert rule =~ "overflow-wrap: anywhere"
  end

  test "Edit replaces the reader and View restores a single footnote and video", %{conn: conn} do
    page = open_paper(conn)
    assert has_element?(page, "#paper-body video[loop]")
    assert has_element?(page, "#paper-body #fn-kilde", "Harbour log")

    page |> element("#paper-edit-toggle") |> render_click()
    assert has_element?(page, "#paper-edit-toggle[data-editing=true]", "View")
    assert has_element?(page, "main > .bp-paper-editor #video-form-clip")
    assert has_element?(page, ".bp-paper-contextual-preview #fn-kilde", "Harbour log")
    refute has_element?(page, "#paper-body")
    refute has_element?(page, "main video")
    assert_single_footnote(page)

    page |> element("#paper-edit-toggle") |> render_click()
    assert has_element?(page, "#paper-body:not([hidden]) h1", "Harbour notes")
    assert has_element?(page, "#paper-body #fn-kilde", "Harbour log")
    assert has_element?(page, "#paper-body video[loop]")
    refute has_element?(page, ".bp-paper-editor")
    assert_single_footnote(page)
  end

  defp assert_single_footnote(page) do
    doc = page |> render() |> LazyHTML.from_document()
    assert Enum.count(LazyHTML.query(doc, ~s([id="fn-kilde"]))) == 1
  end

  describe "Chromium print layout" do
    @describetag :studio_browser
    @describetag :tmp_dir

    unless System.get_env("BP_STUDIO_BROWSER_TEST") == "1" do
      @describetag skip: "Set BP_STUDIO_BROWSER_TEST=1 and install Playwright to run print tests"
    end

    for view <- ~w(reader email tui) do
      test "prints only the article in #{view}", %{conn: conn, tmp_dir: dir} do
        page = open_paper(conn)
        text = check_browser(page, dir, unquote(view))
        compact = String.replace(text, ~r/\s+/, "")

        assert length(:binary.matches(compact, "Harbournotes")) == 1

        for expected <- [
              "The tide turns at noon.",
              @plain,
              "Shell",
              @tab,
              "Windows",
              "Moor with the winch.",
              "Harbour log"
            ] do
          assert compact =~ String.replace(expected, " ", "")
        end

        for unwanted <-
              ~w(MiraTestreader Defaultworkspaceadmin Addblock Undo Redo Createplan Grill
                           Golang InactiveCode macOS InactivePanel BarkparkMail pdrender) do
          refute compact =~ unwanted
        end
      end
    end

    test "Edit keeps its usual print layout", %{conn: conn, tmp_dir: dir} do
      page = open_paper(conn)
      page |> element("#paper-edit-toggle") |> render_click()
      check_browser(page, dir, "edit")
    end
  end

  defp check_browser(page, dir, view) do
    path = Path.join(dir, "paper.html")
    File.write!(path, page |> element("main") |> render() |> layout())
    args = ["--input-type=module", "-e", browser(), path, view]
    {output, status} = System.cmd("node", args, stderr_to_stdout: true)
    assert status == 0, output
    output
  end

  defp browser do
    ~S"""
    import assert from 'node:assert/strict';
    import { readFileSync } from 'node:fs';
    import { resolvePlaywright } from '../scripts/studio-desk-measure.mjs';

    const [path, view] = process.argv.slice(1);
    const { pw } = resolvePlaywright();
    const browser = await pw.chromium.launch();
    try {
      const page = await browser.newPage();
      // Only the layout's inline view controls need to run. Keep the test offline.
      await page.route(/^https?:/, route => route.abort());
      await page.setContent(readFileSync(path, 'utf8'));
      const article = page.locator('#paper-body');
      const editor = page.locator('.bp-paper-editor');
      assert.match(await page.locator('#paper-presence').innerText(), /Mira Testreader/);
      const email = page.locator('.bp-view-toggle--email');
      const tui = page.locator('.bp-view-toggle:not(.bp-view-toggle--email):not(.bp-mode-toggle)');
      if (view === 'edit') {
        assert.equal(await article.count(), 0);
        assert.equal(await editor.locator('#fn-kilde').count(), 1);
        assert.ok(await editor.isVisible());
        await page.emulateMedia({ media: 'print' });
        assert.ok(await editor.isVisible());
        assert.ok(await page.locator('#paper-presence').isVisible());
        assert.equal(await page.locator('#paper-action-bar').isVisible(), false);
        for (const toggle of [email, tui]) {
          await page.emulateMedia({ media: 'screen' });
          await toggle.click();
          await page.emulateMedia({ media: 'print' });
          assert.equal(await page.locator('main').isVisible(), false);
          await page.emulateMedia({ media: 'screen' });
          await toggle.click();
        }
      } else {
        await checkReader(page, article, email, tui);
      }
    } finally {
      await browser.close();
    }

    async function checkReader(page, article, email, tui) {
      assert.ok(await article.isVisible());
      // LiveView normally marks the open tab and hides the other panels. Open the
      // second plain tab so the printed name has to follow the reader's choice.
      for (const [kind, open] of [['bp-code-tabs', 0], ['bp-tabs', 1]]) {
        await article.locator(`.${kind}`).evaluate((block, [kind, open]) => {
          block.querySelectorAll(`.${kind}__tab`).forEach((tab, i) => {
            tab.setAttribute('aria-selected', String(i === open));
            tab.classList.toggle(`${kind}__tab--active`, i === open);
          });
          block.querySelectorAll(`.${kind}__panel`).forEach((panel, i) => panel.hidden = i !== open);
        }, [kind, open]);
      }
      const code = article.locator('.bp-codeblock:visible');
      assert.equal(await code.count(), 2);
      assert.ok(await code.evaluateAll(nodes => nodes.every(el => el.scrollWidth > el.clientWidth)));

      if (view !== 'reader') {
        // Feed silent live audio to the paper's video and a native audio element.
        const media = article.locator('video, audio');
        await article.evaluate(async body => {
          const context = new AudioContext();
          await context.resume();
          const stream = context.createMediaStreamDestination().stream;
          const audio = body.appendChild(document.createElement('audio'));
          for (const player of [body.querySelector('video'), audio]) {
            player.srcObject = stream;
            await player.play();
          }
        });
        const paused = () => media.evaluateAll(players => players.map(p => p.paused));
        assert.deepEqual(await paused(), [false, false]);
        await (view === 'email' ? email : tui).click();
        assert.deepEqual(await paused(), [true, true]);
        // A late play event must not restart sound behind the alternate view.
        await media.evaluateAll(players => Promise.all(players.map(async player => {
          try { await player.play(); }
          catch (error) { if (error.name !== 'AbortError') throw error; }
        })));
        assert.deepEqual(await paused(), [true, true]);
      }

      const ids = await page.locator('[id]').evaluateAll(nodes => nodes.map(n => n.id));
      assert.ok(ids.includes('fn-kilde'));
      assert.equal(new Set(ids).size, ids.length);
      const visible = () => page.locator('main:visible, #bp-mailapp:visible, #bp-terminal:visible')
        .evaluateAll(nodes => nodes.map(el => el.id || el.tagName));
      const selected = { reader: 'MAIN', email: 'bp-mailapp', tui: 'bp-terminal' }[view];
      assert.deepEqual(await visible(), [selected]);
      assert.equal(await article.isVisible(), view === 'reader');

      // A4 at 96 CSS pixels per inch. Even clipped text can appear in innerText.
      await page.setViewportSize({ width: 794, height: 1123 });
      await page.emulateMedia({ media: 'print' });
      assert.deepEqual(await visible(), ['MAIN']);
      assert.ok(await article.isVisible());
      assert.equal(await page.locator('.bp-view-controls').isVisible(), false);
      assert.equal(await page.locator('main > :not(#paper-body):visible').count(), 0);
      // The open tabs' names are the only controls left on paper.
      assert.deepEqual(
        await page.locator('main :is(button, select, textarea, input):visible').allInnerTexts(),
        ['Shell', 'Windows']
      );
      assert.equal(await code.count(), 2);
      assert.ok(await code.evaluateAll(nodes => nodes.every(el => {
        const box = el.getBoundingClientRect();
        return el.scrollWidth <= el.clientWidth && box.left >= 0 && box.right <= innerWidth;
      })));
      process.stdout.write(await page.locator('body').innerText());

      await page.emulateMedia({ media: 'screen' });
      assert.deepEqual(await visible(), [selected]);
      assert.equal(await article.isVisible(), view === 'reader');
    }
    """
  end
end
