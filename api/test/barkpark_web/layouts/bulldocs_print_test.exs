defmodule BarkparkWeb.Layouts.BulldocsPrintTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias Barkpark.PortableDoc.Render

  @long_word String.duplicate("x", 240)
  @plain "PlainStart #{@long_word} PlainEnd"
  @tab "TabStart #{@long_word} TabEnd"

  defp article do
    blocks = [
      %{"type" => "code", "value" => @plain},
      %{
        "type" => "code-tabs",
        "tabs" => [
          %{"label" => "Shell", "language" => "sh", "value" => @tab},
          %{"label" => "Go", "language" => "go", "value" => "InactiveCode"}
        ]
      }
    ]

    content = """
    <main class="bp-paper-shell bp-paper-surface bp-paper-article">
      <h1>Harbour notes</h1>
      <p>The tide turns at noon.</p>
      #{Render.render_blocks(blocks, %{style: :article})}
    </main>
    """

    render_component(&BarkparkWeb.Layouts.bulldocs/1, %{
      inner_content: {:safe, content},
      page_title: "Paper",
      conn: nil,
      csp_nonce: "test-nonce"
    })
  end

  # Keep the print rules covered in the regular suite without a browser.
  defp print_css do
    Regex.scan(~r/@media print\s+\{(?:[^{}]|\{[^{}]+\})+\}/, article())
    |> Enum.map_join("\n", &hd/1)
  end

  test "print restores the article hidden by either alternate view" do
    css = print_css()

    for mode <- ["bp-email", "bp-tui"] do
      selector = Regex.escape("body.#{mode} .bp-paper-shell.bp-paper-article")
      assert css =~ ~r/#{selector}[^{]+\{[^}]+display:\s+block;/
    end
  end

  test "printed code overrides the renderer's inline scrolling and preserves line breaks" do
    code_rule = ~r/\.bp-paper-article \.bp-codeblock\s+\{([^}]+)\}/
    assert [_, rule] = Regex.run(code_rule, print_css())
    assert rule =~ "white-space: pre-wrap !important"
    assert rule =~ "overflow-x: visible !important"
    assert rule =~ "overflow-wrap: anywhere"
  end

  for view <- ~w(reader email tui) do
    @tag :requires_node
    @tag :tmp_dir
    test "Chromium prints the whole article and returns to #{view}", %{tmp_dir: dir} do
      path = Path.join(dir, "paper.html")
      File.write!(path, article())

      {output, status} =
        System.cmd("node", ["--input-type=module", "-e", browser(), path, unquote(view)],
          stderr_to_stdout: true
        )

      assert status == 0, output
      {text, 0} = System.cmd("pdftotext", ["-raw", path <> ".pdf", "-"])

      # PDF line breaks can fall in the middle of the long identifier.
      compact = String.replace(text, ~r/\s+/, "")

      for expected <- ["Harbour notes", "The tide turns at noon.", @plain, @tab] do
        assert compact =~ String.replace(expected, " ", "")
      end

      refute compact =~ "InactiveCode"
      refute compact =~ "BarkparkMail"
      refute compact =~ "pdrender"
    end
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
      // LiveView normally hides inactive panels when it mounts.
      await page.locator('.bp-code-tabs__panel').nth(1).evaluate(el => el.hidden = true);
      const code = page.locator('.bp-codeblock:visible');
      assert.equal(await code.count(), 2);
      assert.ok(await code.evaluateAll(nodes => nodes.every(el => el.scrollWidth > el.clientWidth)));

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

      // PDF extractors can recover clipped text. Check the printed boxes too.
      await page.emulateMedia({ media: 'print' });
      assert.deepEqual(await visible(), ['MAIN']);
      assert.equal(await code.count(), 2);
      assert.ok(await code.evaluateAll(nodes => nodes.every(el => el.scrollWidth <= el.clientWidth)));
    } finally {
      await browser.close();
    }
    """
  end
end
