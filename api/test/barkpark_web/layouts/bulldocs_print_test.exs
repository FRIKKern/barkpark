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
          %{"label" => "Go", "language" => "go", "value" => "InactiveCode"}
        ]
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
      selector = Regex.escape("body.#{mode} .bp-paper-shell.bp-paper-article")
      assert css =~ ~r/#{selector}[^{]+\{[^}]+display:\s+block;/
    end
  end

  test "print hides the editor, presence and every other sibling of the paper body" do
    css = print_css()
    assert css =~ ~r/\.bp-paper-shell > :not\(#paper-body\)[^{]*\{[^}]*display: none !important/
    assert css =~ ~r/\.bp-paper-shell > #paper-body\[hidden\]\s*\{[^}]*display: block/
  end

  test "printed code overrides the renderer's inline scrolling and preserves line breaks" do
    code_rule = ~r/\.bp-paper-article \.bp-codeblock\s+\{([^}]+)\}/
    assert [_, rule] = Regex.run(code_rule, print_css())
    assert rule =~ "white-space: pre-wrap !important"
    assert rule =~ "overflow-x: visible !important"
    assert rule =~ "overflow-wrap: anywhere"
  end

  test "editing keeps the saved article available for print", %{conn: conn} do
    page = open_paper(conn)
    page |> element("#paper-edit-toggle") |> render_click()
    assert has_element?(page, ".bp-paper-editor")
    assert has_element?(page, "#paper-body[hidden] h1", "Harbour notes")
    page |> element("#paper-edit-toggle") |> render_click()
    assert has_element?(page, "#paper-body:not([hidden]) h1", "Harbour notes")
    refute has_element?(page, ".bp-paper-editor")
  end

  for view <- ~w(reader email tui), mode <- ~w(read edit) do
    @tag :requires_node
    @tag :tmp_dir
    test "Chromium prints only the article in #{view} (#{mode})", %{conn: conn, tmp_dir: dir} do
      page = open_paper(conn)
      if unquote(mode) == "edit", do: page |> element("#paper-edit-toggle") |> render_click()
      path = Path.join(dir, "paper.html")
      File.write!(path, page |> element("main") |> render() |> layout())

      args = ["--input-type=module", "-e", browser(), path, unquote(view), unquote(mode)]
      {output, status} = System.cmd("node", args, stderr_to_stdout: true)

      assert status == 0, output
      {text, 0} = System.cmd("pdftotext", ["-raw", path <> ".pdf", "-"])

      # PDF line breaks can fall in the middle of the long identifier.
      compact = String.replace(text, ~r/\s+/, "")

      assert length(:binary.matches(compact, "Harbournotes")) == 1

      for expected <- ["The tide turns at noon.", @plain, @tab] do
        assert compact =~ String.replace(expected, " ", "")
      end

      for unwanted <- ~w(MiraTestreader Defaultworkspaceadmin Addblock Undo Redo Createplan Grill
                         Shell InactiveCode BarkparkMail pdrender) do
        refute compact =~ unwanted
      end
    end
  end

  defp browser do
    ~S"""
    import assert from 'node:assert/strict';
    import { readFileSync } from 'node:fs';
    import { resolvePlaywright } from '../scripts/studio-desk-measure.mjs';

    const [path, view, mode] = process.argv.slice(1);
    const { pw } = resolvePlaywright();
    const browser = await pw.chromium.launch();
    try {
      const page = await browser.newPage();
      // Only the layout's inline view controls need to run. Keep the test offline.
      await page.route(/^https?:/, route => route.abort());
      await page.setContent(readFileSync(path, 'utf8'));
      // LiveView normally hides inactive panels when it mounts.
      const article = page.locator('#paper-body');
      const editor = page.locator('.bp-paper-editor');
      assert.equal(await article.count(), 1);
      assert.match(await page.locator('#paper-presence').innerText(), /Mira Testreader/);
      assert.equal(await editor.isVisible(), mode === 'edit');
      assert.equal(await article.isVisible(), mode === 'read');
      if (mode === 'edit') assert.ok(await editor.locator('.bp-paper-add-block').isVisible());
      await article.locator('.bp-code-tabs__panel').nth(1).evaluate(el => el.hidden = true);
      const code = article.locator('.bp-codeblock:visible');
      if (mode === 'read') {
        assert.equal(await code.count(), 2);
        assert.ok(await code.evaluateAll(nodes => nodes.every(el => el.scrollWidth > el.clientWidth)));
      }

      if (view === 'email') await page.locator('.bp-view-toggle--email').click();
      if (view === 'tui') {
        await page.locator('.bp-view-toggle:not(.bp-view-toggle--email):not(.bp-mode-toggle)').click();
      }

      const visible = () => page.locator('main:visible, #bp-mailapp:visible, #bp-terminal:visible')
        .evaluateAll(nodes => nodes.map(el => el.id || el.tagName));
      const selected = { reader: 'MAIN', email: 'bp-mailapp', tui: 'bp-terminal' }[view];
      assert.deepEqual(await visible(), [selected]);
      await page.pdf({ path: path + '.pdf', format: 'A4' });
      assert.deepEqual(await visible(), [selected]);
      assert.equal(await editor.isVisible(), view === 'reader' && mode === 'edit');
      assert.equal(await article.isVisible(), view === 'reader' && mode === 'read');

      // PDF extractors can recover clipped text. Check the printed boxes too.
      await page.emulateMedia({ media: 'print' });
      assert.deepEqual(await visible(), ['MAIN']);
      assert.ok(await article.isVisible());
      assert.equal(await page.locator('main > :not(#paper-body):visible').count(), 0);
      assert.equal(await page.locator('main :is(button, select, textarea, input):visible').count(), 0);
      assert.equal(await code.count(), 2);
      assert.ok(await code.evaluateAll(nodes => nodes.every(el => el.scrollWidth <= el.clientWidth)));
    } finally {
      await browser.close();
    }
    """
  end
end
