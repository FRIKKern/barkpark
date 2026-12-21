defmodule BarkparkWeb.Studio.PaperEditor.SectionColumnsEditorTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias Barkpark.PortableDoc.Render.SectionLayout
  alias BarkparkWeb.Studio.StudioLive.Blocks
  alias BarkparkWeb.Studio.StudioLive.Components.PaperEditor
  alias BarkparkWeb.Studio.StudioLive.PaperCanvas

  @editor_shell_css Path.expand(
                      "../../../../../priv/static/assets/bp-paper-editor-shell.css",
                      __DIR__
                    )

  test "pure Section layout decisions preserve canonical parsing" do
    assert SectionLayout.grid(%{"layout" => %{"mode" => "grid", "tracks" => "3", "gap" => "sm"}}) ==
             %{
               class: "bp-section__grid",
               style: "--bp-tracks:3;--bp-grid-gap:var(--bp-space-sm,0.8rem)"
             }

    assert SectionLayout.grid(%{"layout" => %{"mode" => "stack"}}) == nil
    assert SectionLayout.frame_class(%{"variant" => "wide"}) == "bp-section--wide"
    assert SectionLayout.frame_class(%{"variant" => "unknown"}) == nil

    assert SectionLayout.cell_style(%{"span" => "2", "order" => "-1"}) ==
             "grid-column:span 2;order:-1"

    assert SectionLayout.cell_style(%{"span" => "0", "order" => "bad"}) == nil
    refute SectionLayout.stack_rules?(%{"blocks" => [%{"type" => "heading"}]}, :article)
    assert SectionLayout.stack_rules?(%{"blocks" => [%{"type" => "heading"}]}, :email)
  end

  test "Section title patches distinguish omission, clearing, preserved whitespace, and invalid values" do
    section = %{
      "id" => "section",
      "type" => "section",
      "title" => "Existing",
      "layout" => %{"mode" => "grid"},
      "unknown" => %{"kept" => true},
      "blocks" => []
    }

    assert Blocks.build_block_patch(section, %{}) == %{}
    assert Blocks.build_block_patch(section, %{"title" => "   "}) == %{"title" => nil}

    assert Blocks.build_block_patch(section, %{"title" => "  Revised  "}) == %{
             "title" => "  Revised  "
           }

    assert Blocks.resolve_block_form([section], %{
             "block_id" => "section",
             "title" => "  Revised  "
           }) ==
             {:ok,
              %{
                "op" => "patch-block",
                "id" => "section",
                "patch" => %{"title" => "  Revised  "}
              }}

    assert Blocks.resolve_block_form([section], %{"block_id" => "section"}) ==
             {:ok, %{"op" => "patch-block", "id" => "section", "patch" => %{}}}

    assert Blocks.resolve_block_form([section], %{"block_id" => "section", "title" => %{}}) ==
             {:error, {:source_validation, :invalid_section_title}}

    html = render_fields(section)
    tree = LazyHTML.from_fragment(html)
    title = LazyHTML.query(tree, "form[name='section-config'] textarea[name='title']")

    assert Enum.count(LazyHTML.query(tree, "#section-controls-section")) == 1

    assert Enum.count(
             LazyHTML.query(
               tree,
               "#section-form-section[data-test-id='paper-section-config-editor']"
             )
           ) == 1

    assert LazyHTML.text(title) == "Existing"
    assert Enum.count(title) == 1
  end

  test "Section title paint and Configure fallback focus one canonical scalar field" do
    for section <- [
          %{
            "id" => "section",
            "type" => "section",
            "title" =>
              "Existing title that is deliberately long enough to wrap without collapsing the reader geometry",
            "blocks" => [paragraph("inside", "Nested draft")]
          },
          %{
            "id" => "section",
            "type" => "section",
            "title" =>
              "Existing title that is deliberately long enough to wrap without collapsing the reader geometry",
            "layout" => %{"mode" => "grid", "tracks" => 2},
            "blocks" => [paragraph("inside", "Nested draft")]
          }
        ] do
      tree = section |> render_fields(canvas_enabled: true) |> LazyHTML.from_fragment()
      frame = LazyHTML.query(tree, "[data-paper-section-editor-frame]")
      title_editor = LazyHTML.query(frame, "[data-paper-section-title-editor]")
      title_form = LazyHTML.query(title_editor, "form[name='section-config']")
      title_input = LazyHTML.query(title_form, "textarea[name='title']")
      paint = LazyHTML.query(title_editor, "[data-paper-section-title-paint]")
      fallback = LazyHTML.query(tree, "[data-paper-section-title-panel-trigger]")
      title_dom_id = section_title_dom_id("section")

      assert Enum.count(title_editor) == 1
      assert LazyHTML.attribute(title_form, "id") == ["section-form-section"]
      assert LazyHTML.attribute(title_form, "phx-change") == ["paper-block-autosave"]
      assert LazyHTML.attribute(title_input, "id") == [title_dom_id]

      assert LazyHTML.text(title_input) ==
               "Existing title that is deliberately long enough to wrap without collapsing the reader geometry"

      assert LazyHTML.attribute(title_input, "rows") == ["1"]
      assert LazyHTML.attribute(title_input, "phx-hook") == ["BarkparkPaperAutoSize"]
      assert LazyHTML.attribute(paint, "type") == ["button"]
      assert LazyHTML.attribute(paint, "aria-controls") == [title_dom_id]

      assert LazyHTML.text(paint) ==
               "Existing title that is deliberately long enough to wrap without collapsing the reader geometry"

      assert LazyHTML.attribute(paint, "phx-click") == [
               ~s([["focus",{"to":"##{title_dom_id}"}]])
             ]

      assert LazyHTML.attribute(fallback, "aria-controls") == [title_dom_id]

      assert LazyHTML.attribute(fallback, "phx-click") == [
               ~s([["focus",{"to":"##{title_dom_id}"}]])
             ]

      assert LazyHTML.text(fallback) == "Edit title"

      assert Enum.count(LazyHTML.query(tree, "form[name='section-config']")) == 1

      assert Enum.empty?(
               LazyHTML.query(
                 tree,
                 "#section-controls-section [name='title']"
               )
             )

      nested_editor_count =
        Enum.count(LazyHTML.query(frame, "[data-test-id='paper-canvas-run']")) +
          Enum.count(LazyHTML.query(frame, "[data-test-id='paper-block-editor-wc']"))

      assert nested_editor_count == 1
      assert Enum.empty?(LazyHTML.query(title_form, "[data-test-id='paper-canvas-run']"))
      assert Enum.empty?(LazyHTML.query(title_form, "[data-test-id='paper-block-editor-wc']"))
    end
  end

  test "absent and empty Section titles stay zero-flow until Configure focuses the same field" do
    for title <- [:absent, nil, ""] do
      section = %{"id" => "section", "type" => "section", "blocks" => []}
      section = if title == :absent, do: section, else: Map.put(section, "title", title)
      tree = section |> render_fields() |> LazyHTML.from_fragment()
      title_editor = LazyHTML.query(tree, "[data-paper-section-title-editor]")
      title_dom_id = section_title_dom_id("section")
      title_input = LazyHTML.query(title_editor, "##{title_dom_id}")
      fallback = LazyHTML.query(tree, "[data-paper-section-title-panel-trigger]")

      assert LazyHTML.attribute(title_editor, "data-paper-section-title-empty") == ["true"]
      assert Enum.empty?(LazyHTML.query(title_editor, "[data-paper-section-title-paint]"))
      assert LazyHTML.text(title_input) == ""
      assert LazyHTML.text(fallback) == "Add title"

      assert LazyHTML.attribute(fallback, "phx-click") == [
               ~s([["focus",{"to":"##{title_dom_id}"}]])
             ]
    end
  end

  test "Section title focus selectors encode authored block IDs without changing submissions" do
    block_id = "section: foo/[title]#?"
    title_dom_id = section_title_dom_id(block_id)

    tree =
      %{"id" => block_id, "type" => "section", "title" => "Authored", "blocks" => []}
      |> render_fields()
      |> LazyHTML.from_fragment()

    form = LazyHTML.query(tree, "form[name='section-config']")
    textarea = LazyHTML.query(form, "textarea[name='title']")
    paint = LazyHTML.query(tree, "[data-paper-section-title-paint]")
    fallback = LazyHTML.query(tree, "[data-paper-section-title-panel-trigger]")

    assert LazyHTML.attribute(textarea, "id") == [title_dom_id]
    assert LazyHTML.attribute(LazyHTML.query(form, "label"), "for") == [title_dom_id]
    assert LazyHTML.attribute(paint, "aria-controls") == [title_dom_id]
    assert LazyHTML.attribute(fallback, "aria-controls") == [title_dom_id]

    assert LazyHTML.attribute(paint, "phx-click") == [
             ~s([["focus",{"to":"##{title_dom_id}"}]])
           ]

    assert LazyHTML.attribute(fallback, "phx-click") == [
             ~s([["focus",{"to":"##{title_dom_id}"}]])
           ]

    assert LazyHTML.attribute(LazyHTML.query(form, "input[name='block_id']"), "value") == [
             block_id
           ]

    refute title_dom_id =~ block_id
  end

  test "Columns is addable and editor-only wide geometry follows reader evidence bands" do
    html = render_component(&PaperEditor.paper_block_editor/1, slug: "paper", blocks: [])
    css = File.read!(@editor_shell_css)

    assert html =~ ~s(<option value="columns">Columns</option>)

    assert css =~
             ~S|.bp-paper-edit-block[data-block-type="columns"]:has([data-paper-columns-editor-frame])|

    assert css =~
             ~S|.bp-paper-edit-block[data-block-type="section"]:has([data-paper-section-editor-frame].bp-section--wide)|

    assert css =~
             ~S|.bp-section__cell > .bp-paper-edit-wc:first-child .bp-paper-editor-body .ProseMirror > :first-child {
  margin-top: 0;
}|

    assert css =~
             ~S|:is(.bp-section__cell, .bp-cols__c) > .bp-paper-contextual-editor:first-child > [data-paper-columns-editor-frame] {
  margin-top: 0;
}|

    assert css =~
             ~S|:is(.bp-section__cell, .bp-cols__c) > .bp-paper-edit-wc:first-child bp-paper-editor[data-editor-mode="table"] .bp-table {
  margin-top: 0;
}|

    assert css =~ ".bp-paper-contextual-controls--section[open]"

    assert css =~
             ~S|:is(.bp-section__cell, .bp-cols__c) > .bp-paper-contextual-editor:first-child > [data-paper-terminal-editor-frame] {
  margin-top: 0;
}|

    assert css =~
             ~S|:is(.bp-section__cell, .bp-cols__c) > .bp-paper-contextual-editor:first-child > [data-test-id="paper-terminal-readonly"] > .bp-term {
  margin-top: 0;
}|

    assert css =~ ".bp-paper-contextual-controls--section[open] > .bp-paper-contextual-panel"
    assert css =~ ".bp-paper-contextual-controls--columns-empty {"
  end

  test "Columns first contextual paragraph clears only the nested wrapper margin" do
    selector =
      ".bp-cols__c > :is(.bp-paper-edit-canvas, .bp-paper-edit-wc):first-child .bp-paper-editor-body .ProseMirror > :first-child"

    columns = %{
      "id" => "columns",
      "type" => "columns",
      "columns" => [[paragraph("first", "First"), paragraph("second", "Second")]]
    }

    # The server emits the hosts; JS mounts this editor body inside each host.
    body =
      ~s|<div class="bp-paper-editor-body"><div class="ProseMirror"><p>First</p><p>Second</p></div></div>|

    for {canvas_enabled, wrapper, host} <- [
          {true, ".bp-paper-edit-canvas", "bp-paper-canvas"},
          {false, ".bp-paper-edit-wc", "bp-paper-editor"}
        ] do
      html = render_fields(columns, canvas_enabled: canvas_enabled)
      tree = LazyHTML.from_fragment(html)

      assert Enum.count(LazyHTML.query(tree, ".bp-cols__c > #{wrapper}:first-child > #{host}")) ==
               1

      mounted =
        html
        |> String.replace("</#{host}>", body <> "</#{host}>")
        |> LazyHTML.from_fragment()

      # LazyHTML cannot match this :is(...) + :first-child combination. Query each
      # equivalent arm; the source assertion below still pins the full CSS selector.
      arm = String.replace(selector, ":is(.bp-paper-edit-canvas, .bp-paper-edit-wc)", wrapper)

      # Only the first paragraph in the first wrapper, never later paragraphs/runs.
      assert Enum.count(LazyHTML.query(mounted, arm)) == 1
      assert LazyHTML.text(LazyHTML.query(mounted, arm)) == "First"
    end

    outside =
      LazyHTML.from_fragment("""
      <div class="bp-paper-editor">
        <div class="bp-paper-edit-canvas"><bp-paper-canvas>#{body}</bp-paper-canvas></div>
        <div class="bp-paper-edit-wc"><bp-paper-editor>#{body}</bp-paper-editor></div>
      </div>
      <div class="bp-canvas-section"><div class="bp-section__grid">
        <div class="bp-cols"><div class="bp-cols__c"><p>Native wrapperless column</p></div></div>
        <p>Native section paragraph</p>
      </div></div>
      <div class="bp-cols__c"><p>Earlier block</p>
        <div class="bp-paper-edit-canvas"><bp-paper-canvas>#{body}</bp-paper-canvas></div>
      </div>
      """)

    for wrapper <- [".bp-paper-edit-canvas", ".bp-paper-edit-wc"] do
      arm = String.replace(selector, ":is(.bp-paper-edit-canvas, .bp-paper-edit-wc)", wrapper)
      assert Enum.empty?(LazyHTML.query(outside, arm))
    end

    css = File.read!(@editor_shell_css)
    assert css =~ selector <> " {\n  margin-top: 0;\n}"

    # The top-level first paragraph deliberately retains its paragraph margin.
    assert css =~
             ".ProseMirror > :first-child:not(p) { margin-top: 0; }"
  end

  test "stack Section keeps reader chrome and mounts maximal contextual canvas runs" do
    section = %{
      "id" => "section",
      "type" => "section",
      "title" => "Overview",
      "blocks" => [paragraph("one", "One"), paragraph("two", "Two")]
    }

    html = render_fields(section, canvas_enabled: true)
    tree = LazyHTML.from_fragment(html)

    assert html =~ ~s(data-test-id="paper-section-editor")
    assert html =~ "bp-paper-contextual-controls--section"
    assert html =~ ~s(data-paper-section-editor-frame)
    assert html =~ ~s(<hr class="bp-hr" style="border-top-width:1px")

    assert LazyHTML.text(LazyHTML.query(tree, "[data-paper-section-title-paint]")) ==
             "Overview"

    assert Enum.count(LazyHTML.query(tree, "[data-test-id='paper-canvas-run']")) == 1

    assert LazyHTML.attribute(
             LazyHTML.query(tree, "[data-test-id='paper-canvas-run']"),
             "data-paper-container-kind"
           ) == ["section"]

    assert html =~ PaperCanvas.section_run_slug("paper", "section")
  end

  test "Section structural form emits a fenced vector and appends paragraphs" do
    section = %{
      "id" => "section",
      "type" => "section",
      "blocks" => [
        Map.put(paragraph("first", "One"), "locked", true),
        paragraph("second:part", "Two")
      ]
    }

    tree = section |> render_fields() |> LazyHTML.from_fragment()
    form = LazyHTML.query(tree, "#section-structure-form-section")

    assert LazyHTML.attribute(form, "phx-submit") == ["paper-edit-block"]
    assert LazyHTML.attribute(form, "phx-change") == []

    assert LazyHTML.attribute(LazyHTML.query(form, "input[name='section-child-count']"), "value") ==
             ["2"]

    assert LazyHTML.attribute(
             LazyHTML.query(form, "input[name^='section-child-'][name$='-id']"),
             "value"
           ) == ["first", "second:part"]

    assert LazyHTML.attribute(LazyHTML.query(form, "button[name='section-action']"), "value") == [
             "up:first",
             "down:first",
             "remove:first",
             "up:second:part",
             "down:second:part",
             "remove:second:part",
             "add"
           ]

    assert Enum.count(LazyHTML.query(form, "button[value='add']")) == 1

    assert LazyHTML.attribute(LazyHTML.query(form, "button[value='remove:first']"), "disabled") ==
             [""]

    assert Enum.count(LazyHTML.query(form, "[data-test-id='paper-structure-locked-note']")) == 1

    empty = render_fields(%{"id" => "empty", "type" => "section", "blocks" => []})
    empty_tree = LazyHTML.from_fragment(empty)

    assert Enum.count(LazyHTML.query(empty_tree, "button[name='section-action'][value='add']")) ==
             1
  end

  test "untitled stack Section opening with a heading omits both rules" do
    section = %{
      "id" => "section",
      "type" => "section",
      "blocks" => [%{"id" => "h", "type" => "heading", "level" => 2, "content" => []}]
    }

    html = render_fields(section, canvas_enabled: false)
    refute html =~ ~s(<hr class="bp-hr")
  end

  test "normal Section omits a class while fixed frame variants stay on the inner box" do
    normal = render_fields(%{"id" => "normal", "type" => "section", "blocks" => []})

    wide =
      render_fields(%{"id" => "wide", "type" => "section", "variant" => "wide", "blocks" => []})

    assert LazyHTML.attribute(
             LazyHTML.query(LazyHTML.from_fragment(normal), "[data-paper-section-editor-frame]"),
             "class"
           ) == []

    assert LazyHTML.attribute(
             LazyHTML.query(LazyHTML.from_fragment(wide), "[data-paper-section-editor-frame]"),
             "class"
           ) == ["bp-section--wide"]
  end

  test "grid Section keeps source cells, placement, recursive editors, and controls outside grid" do
    section = %{
      "id" => "section",
      "type" => "section",
      "title" => "Grid",
      "layout" => %{"mode" => "grid", "tracks" => 3, "gap" => "lg"},
      "blocks" => [
        paragraph("first", "First")
        |> Map.merge(%{"span" => 2, "order" => 9, "unknown" => "kept"}),
        paragraph("second", "Second") |> Map.put("order", -1)
      ]
    }

    html = render_fields(section, canvas_enabled: true)
    tree = LazyHTML.from_fragment(html)
    grid = LazyHTML.query(tree, ".bp-section__grid")

    assert LazyHTML.attribute(grid, "style") == [
             "--bp-tracks:3;--bp-grid-gap:var(--bp-space-lg,2.4rem)"
           ]

    assert LazyHTML.attribute(LazyHTML.query(grid, ".bp-section__cell"), "style") == [
             "grid-column:span 2;order:9",
             "order:-1"
           ]

    assert LazyHTML.attribute(
             LazyHTML.query(grid, "[data-test-id='paper-block-editor-wc']"),
             "id"
           ) == ["paper-ed-first", "paper-ed-second"]

    assert Enum.empty?(LazyHTML.query(grid, "form"))
    assert Enum.count(LazyHTML.query(tree, "form[name='section-config']")) == 1
    assert Enum.count(LazyHTML.query(tree, "[data-test-id='paper-section-grid-order-note']")) == 1
    assert html =~ "Move changes source order; existing grid placement is retained."
    refute html =~ ~s(data-paper-container-kind="section")
    assert html =~ "first"
    assert html =~ "second"
  end

  test "Columns preserves source columns and mounts maximal runs with column context" do
    columns = %{
      "id" => "columns",
      "type" => "columns",
      "columns" => [
        [paragraph("left-a", "A"), paragraph("left-b", "B")],
        [paragraph("right", "R")]
      ]
    }

    html = render_fields(columns, canvas_enabled: true)
    tree = LazyHTML.from_fragment(html)
    frame = LazyHTML.query(tree, "[data-paper-columns-editor-frame]")
    runs = LazyHTML.query(frame, "[data-test-id='paper-canvas-run']")

    assert LazyHTML.attribute(frame, "class") == ["bp-cols"]
    assert LazyHTML.attribute(frame, "style") == ["--bp-cols:2"]

    assert LazyHTML.attribute(LazyHTML.query(frame, ".bp-cols__c"), "data-column-index") == [
             "0",
             "1"
           ]

    assert Enum.count(runs) == 2
    assert LazyHTML.attribute(runs, "data-paper-container-kind") == ["columns", "columns"]
    assert LazyHTML.attribute(runs, "data-paper-container-column-index") == ["0", "1"]
    assert html =~ PaperCanvas.columns_run_slug("paper", "columns", 0)
    assert html =~ PaperCanvas.columns_run_slug("paper", "columns", 1)
  end

  test "Columns structural form fences every column and appends paragraphs" do
    columns = %{
      "id" => "columns",
      "type" => "columns",
      "columns" => [
        [],
        [Map.put(paragraph("first", "A"), "locked", true), paragraph("second:part", "B")]
      ]
    }

    tree = columns |> render_fields() |> LazyHTML.from_fragment()
    form = LazyHTML.query(tree, "#columns-structure-form-columns")

    assert LazyHTML.attribute(form, "phx-submit") == ["paper-edit-block"]
    assert LazyHTML.attribute(form, "phx-change") == []

    assert LazyHTML.attribute(LazyHTML.query(form, "input[name='column-count']"), "value") == [
             "2"
           ]

    assert LazyHTML.attribute(
             LazyHTML.query(form, "input[name$='-child-count']"),
             "value"
           ) == ["0", "2"]

    assert LazyHTML.attribute(
             LazyHTML.query(form, "input[name^='column-1-child-'][name$='-id']"),
             "value"
           ) == ["first", "second:part"]

    assert LazyHTML.attribute(LazyHTML.query(form, "button[name='column-action']"), "value") == [
             "add-column",
             "remove-column:0",
             "add:0",
             "remove-column:1",
             "up:1:first",
             "down:1:first",
             "remove:1:first",
             "up:1:second:part",
             "down:1:second:part",
             "remove:1:second:part",
             "add:1"
           ]

    assert LazyHTML.attribute(
             LazyHTML.query(form, "button[value='remove-column:0']"),
             "disabled"
           ) == [""]

    assert LazyHTML.attribute(
             LazyHTML.query(form, "button[value='remove-column:0']"),
             "aria-describedby"
           ) == ["column-Y29sdW1ucw-0-remove-reason"]

    assert LazyHTML.text(
             LazyHTML.query(
               form,
               "[data-column-index='0'] [data-test-id='paper-column-remove-reason']"
             )
           ) =~ "Only the last column can be removed"

    assert LazyHTML.text(
             LazyHTML.query(
               form,
               "[data-column-index='1'] [data-test-id='paper-column-remove-reason']"
             )
           ) =~ "Locked content"

    assert Enum.count(LazyHTML.query(tree, ".bp-paper-contextual-controls--columns")) == 1
    assert Enum.empty?(LazyHTML.query(tree, ".bp-paper-contextual-controls--columns-empty"))

    assert LazyHTML.attribute(LazyHTML.query(form, "button[value='remove:1:first']"), "disabled") ==
             [""]

    assert Enum.count(LazyHTML.query(form, "[data-test-id='paper-structure-locked-note']")) == 1

    empty = render_fields(%{"id" => "empty-columns", "type" => "columns", "columns" => [[], []]})
    empty_tree = LazyHTML.from_fragment(empty)

    assert Enum.count(LazyHTML.query(empty_tree, ".bp-paper-contextual-controls--columns-empty")) ==
             1

    empty_form = LazyHTML.query(empty_tree, "#columns-structure-form-empty-columns")

    assert LazyHTML.attribute(
             LazyHTML.query(empty_form, "button[value='remove-column:1']"),
             "disabled"
           ) == []

    single =
      %{"id" => "single-column", "type" => "columns", "columns" => [[]]}
      |> render_fields()
      |> LazyHTML.from_fragment()

    assert LazyHTML.text(LazyHTML.query(single, "[data-test-id='paper-column-remove-reason']")) =~
             "At least one column is required"

    zero =
      %{"id" => "zero-columns", "type" => "columns", "columns" => []}
      |> render_fields()
      |> LazyHTML.from_fragment()

    assert LazyHTML.attribute(
             LazyHTML.query(zero, "button[name='column-action']"),
             "value"
           ) == ["add-column"]
  end

  test "Columns removal reason uses a unique DOM-safe ID without changing authored identity" do
    authored_id = "columns: foo/[tracks]#?"

    tree =
      %{"id" => authored_id, "type" => "columns", "columns" => [[]]}
      |> render_fields()
      |> LazyHTML.from_fragment()

    form = LazyHTML.query(tree, "[data-test-id='paper-columns-structure-editor']")
    button = LazyHTML.query(form, "button[value='remove-column:0']")
    [reason_id] = LazyHTML.attribute(button, "aria-describedby")
    reason = LazyHTML.query(form, "##{reason_id}")

    assert reason_id ==
             "column-#{Base.url_encode64(authored_id, padding: false)}-0-remove-reason"

    refute reason_id =~ ~r/\s/
    assert LazyHTML.attribute(reason, "id") == [reason_id]
    assert Enum.count(reason) == 1

    assert LazyHTML.attribute(LazyHTML.query(form, "input[name='block_id']"), "value") == [
             authored_id
           ]
  end

  test "generic Beta recursively edits every canonical Columns child" do
    columns = %{
      "id" => "columns",
      "type" => "columns",
      "columns" => [[paragraph("left", "L")], [paragraph("right", "R")]]
    }

    html = render_fields(columns, canvas_enabled: false)
    assert html =~ ~s(id="paper-ed-left")
    assert html =~ ~s(id="paper-ed-right")
    refute html =~ ~s(data-test-id="paper-canvas-run")
  end

  test "malformed whole Columns remains read-only and unchanged" do
    duplicate_across_columns = [[paragraph("duplicate", "A")], [paragraph("duplicate", "B")]]

    nested_duplicate = [
      [
        %{
          "id" => "section",
          "type" => "section",
          "blocks" => [paragraph("nested-duplicate", "Nested")]
        }
      ],
      [%{"id" => "nested-duplicate", "type" => "form", "questions" => []}]
    ]

    for malformed <- [
          nil,
          "opaque",
          [[], %{"opaque" => true}],
          duplicate_across_columns,
          nested_duplicate
        ] do
      html = render_fields(%{"id" => "columns", "type" => "columns", "columns" => malformed})
      assert html =~ ~s(data-test-id="paper-columns-editor")
      assert html =~ "original content is preserved"
      refute html =~ ~s(data-paper-columns-editor-frame)
      refute html =~ ~s(data-test-id="paper-columns-structure-editor")
    end
  end

  test "malformed Section children remain read-only without mounting a partial run" do
    html = render_fields(%{"id" => "section", "type" => "section", "blocks" => ["opaque"]})
    assert html =~ "original content is preserved"
    refute html =~ ~s(data-paper-container-kind="section")
  end

  test "malformed Section fields remain read-only without unsafe preview rendering" do
    for malformed <- [
          %{"id" => "section", "type" => "section", "blocks" => nil},
          %{"id" => "section", "type" => "section", "blocks" => "opaque"},
          %{"id" => "section", "type" => "section", "blocks" => %{}},
          %{"id" => "section", "type" => "section", "title" => %{}, "blocks" => []},
          %{"id" => "section", "type" => "section", "title" => [], "blocks" => []}
        ] do
      html = render_fields(malformed)
      assert html =~ "original content is preserved"
      refute html =~ ~s(data-paper-section-editor-frame)
      refute html =~ ~s(data-test-id="paper-section-config-editor")
      refute html =~ ~s(data-paper-container-kind="section")
    end
  end

  test "whole-tree duplicate identities make nested Section and Columns editors read-only" do
    section = %{
      "id" => "section",
      "type" => "section",
      "blocks" => [%{"id" => "outside-section", "type" => "form", "questions" => []}]
    }

    section_html =
      render_component(&PaperEditor.paper_block_editor/1,
        slug: "paper",
        blocks: [%{"id" => "outside-section", "type" => "form", "questions" => []}, section]
      )

    assert section_html =~ ~s(data-test-id="paper-identity-readonly")
    assert section_html =~ "original content is preserved"
    refute section_html =~ ~s(data-test-id="paper-section-editor")
    refute section_html =~ ~s(data-paper-section-editor-frame)
    refute section_html =~ ~s(id="section-form-section")
    refute section_html =~ ~s(data-test-id="paper-form-editor")
    refute section_html =~ ~s(data-test-id="paper-add-block")
    refute section_html =~ ~s(data-test-id="paper-move-up")

    columns = %{
      "id" => "columns",
      "type" => "columns",
      "columns" => [[paragraph("outside-columns", "Nested")]]
    }

    columns_html =
      render_component(&PaperEditor.paper_block_editor/1,
        slug: "paper",
        blocks: [%{"id" => "outside-columns", "type" => "form", "questions" => []}, columns]
      )

    assert columns_html =~ ~s(data-test-id="paper-identity-readonly")
    assert columns_html =~ "original content is preserved"
    refute columns_html =~ ~s(data-test-id="paper-columns-editor")
    refute columns_html =~ ~s(data-paper-columns-editor-frame)
    refute columns_html =~ ~s(data-test-id="paper-form-editor")
    refute columns_html =~ ~s(data-test-id="paper-add-block")
    refute columns_html =~ ~s(data-test-id="paper-move-up")
  end

  test "identity-unsafe readonly mode does not render a second malformed Section shape" do
    blocks = [
      paragraph("duplicate", "Outside"),
      %{"id" => "section", "type" => "section", "blocks" => "opaque"},
      paragraph("duplicate", "Nested collision")
    ]

    html = render_component(&PaperEditor.paper_block_editor/1, slug: "paper", blocks: blocks)

    assert html =~ ~s(data-test-id="paper-identity-readonly")
    assert html =~ "original content is preserved"
    refute html =~ ~s(data-test-id="paper-section-editor")
    refute html =~ ~s(data-test-id="paper-add-block")
    refute html =~ ~s(data-test-id="paper-move-up")
  end

  test "context extraction preserves absent indexes, requires integer Columns indexes, and finds nested children" do
    assert Blocks.canvas_run_context(%{
             "container_kind" => "section",
             "container_id" => "section",
             "container_run_ids" => ["inside"]
           }) ==
             {:ok,
              %{
                container_kind: "section",
                container_id: "section",
                container_run_ids: ["inside"]
              }}

    assert Blocks.canvas_run_context(%{
             "container_kind" => "columns",
             "container_id" => "columns",
             "container_column_index" => 1,
             "container_run_ids" => ["right"]
           }) ==
             {:ok,
              %{
                container_kind: "columns",
                container_id: "columns",
                container_column_index: 1,
                container_run_ids: ["right"]
              }}

    assert Blocks.canvas_run_context(%{
             "container_kind" => "columns",
             "container_id" => "columns",
             "container_column_index" => "1",
             "container_run_ids" => ["right"]
           }) == {:error, :invalid_container_context}

    nested = %{"id" => "columns", "type" => "columns", "columns" => [[paragraph("left", "L")]]}
    assert Blocks.find_paper_block([nested], "left")["id"] == "left"
  end

  test "footer word count follows reader-visible Section and Columns descendants only" do
    blocks = [
      %{
        "id" => "section",
        "type" => "section",
        "title" => "Section title",
        "blocks" => [paragraph("inside", "three words here")]
      },
      %{
        "id" => "columns",
        "type" => "columns",
        "columns" => [[paragraph("left", "left words")], "opaque"]
      }
    ]

    html = render_component(&PaperEditor.paper_block_editor/1, slug: "paper", blocks: blocks)
    assert html =~ ">7 words<"
  end

  defp render_fields(block, opts) do
    render_component(
      &PaperEditor.paper_block_fields/1,
      [
        block: block,
        root_slug: "paper",
        doc_key: "production:paper:paper",
        paper_rev: 7
      ] ++ opts
    )
  end

  defp render_fields(block), do: render_fields(block, [])

  defp section_title_dom_id(block_id) do
    "section-title-" <> Base.url_encode64(block_id, padding: false)
  end

  defp paragraph(id, text),
    do: %{"id" => id, "type" => "paragraph", "content" => [%{"type" => "text", "value" => text}]}
end
