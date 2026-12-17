defmodule Barkpark.PortableDoc.PacksTest do
  use ExUnit.Case, async: true

  alias Barkpark.PortableDoc.Validate

  @spec_dir Path.expand("../../../priv/portable_doc/spec", __DIR__)
  @app_dir Path.expand("../../../priv/portable_doc_app_packs", __DIR__)
  @core ~w(paragraph heading list blockquote pullquote eyebrow byline ingress divider image video
           figure code diagram equation callout note notes card cards action table section columns
           tabs expandable steps toc footnote)
  @optional %{
    "developer-docs" => ~w(code-tabs diff filetree api-endpoint terminal asciicast),
    "data-viz" =>
      ~w(stat stats stat-grid chart heatmap bar-chart gauge-list pipeline stage lineage duel)
  }
  @apps %{
    "tasks" => ~w(task-list task-detail task-board roadmap status-legend criteria-progress),
    "agent-chat" =>
      ~w(chat-approval chat-plan chat-question chat-thinking chat-todo chat-tool-diff),
    "schema-fields" =>
      ~w(field-string field-slug field-text field-boolean field-select field-datetime
                         field-color field-image field-reference field-number composite arrayOf codelist localizedText),
    "papers" => ~w(paper-links master-ref embed),
    "forms" => ~w(form questionnaire),
    "sheets" => ~w(sheet),
    "sport" => ~w(route)
  }

  defp read(dir, name),
    do: Path.join(dir, name <> ".schema.json") |> File.read!() |> Jason.decode!()

  test "only the 29 core blocks and the two independently versioned packs are public" do
    core = read(@spec_dir, "core")
    assert Enum.sort(Map.keys(core["definitions"]["blocks"])) == Enum.sort(@core)

    for {dir, packs} <- [{Path.join(@spec_dir, "packs"), @optional}, {@app_dir, @apps}] do
      assert Path.wildcard(Path.join(dir, "*.schema.json"))
             |> Enum.map(&Path.basename(&1, ".schema.json")) == Enum.sort(Map.keys(packs))

      for {name, types} <- packs do
        pack = read(dir, name)
        assert pack["x-pack"] == name
        assert {:ok, _} = Version.parse(pack["x-version"])
        assert Enum.sort(Map.keys(pack["definitions"]["blocks"])) == Enum.sort(types)
      end
    end
  end

  test "sheet needs an explicit document declaration and still checks its own fields" do
    doc = %{"blocks" => [%{"type" => "sheet"}]}

    assert Validate.validate(doc) ==
             {:error, [%{code: :unknown_block_type, path: "/blocks/0/type"}]}

    for packs <- ["sheets", ["sheet"], ["tasks"], %{"sheets" => true}] do
      assert Validate.validate(Map.put(doc, "packs", packs)) == Validate.validate(doc)
    end

    declared = Map.put(doc, "packs", ["sheets"])
    assert :ok = Validate.validate(declared)

    assert {:error, [%{code: :wrong_field_type, path: "/blocks/0/tab"}]} =
             Validate.validate(%{declared | "blocks" => [%{"type" => "sheet", "tab" => "bad"}]})
  end

  test "pack scope reaches nested blocks and cannot be widened by a block or another document" do
    for {pack, types} <- Map.merge(@optional, @apps), type <- types do
      block = %{"type" => type}
      section = %{"type" => "section", "packs" => [pack], "blocks" => [block]}
      doc = %{"blocks" => [section]}
      assert :ok = Validate.validate(Map.put(doc, "packs", [pack]))

      assert [%{code: :unknown_block_type, path: "/blocks/0/blocks/0/type"}] =
               Validate.all_errors(doc)

      assert {:error, [%{code: :unknown_block_type, path: "/0/type"}]} =
               Validate.validate([block])
    end
  end

  test "task-list owns both stored names and the synthetic badge is never stored" do
    tasks = read(@app_dir, "tasks")["definitions"]
    assert tasks["blocks"]["task-list"]
    refute tasks["blocks"]["tasks"]
    assert tasks["aliases"]["tasks"]["x-alias-of"] == "task-list"
    assert {:error, [%{code: :unknown_block_type}]} = Validate.validate([%{"type" => "tasks"}])
    assert :ok = Validate.validate(%{"packs" => ["tasks"], "blocks" => [%{"type" => "tasks"}]})

    assert {:error, [%{code: :unknown_block_type}]} =
             Validate.validate(%{
               "packs" => Map.keys(@apps),
               "blocks" => [%{"type" => "pre-gate-badge"}]
             })
  end

  test "nested core and pack blocks share the same document scope" do
    terminal = %{
      "type" => "terminal",
      "blocks" => [%{"type" => "paragraph"}, %{"type" => "sheet"}]
    }

    doc = %{"blocks" => [terminal], "packs" => ["developer-docs"]}

    assert {:error, [%{code: :unknown_block_type, path: "/blocks/0/blocks/1/type"}]} =
             Validate.validate(doc)

    assert :ok = Validate.validate(%{doc | "packs" => ["sheets", "developer-docs", "sheets"]})
  end

  test "only tasks extends literal visualizations with queries, and gauges use share mode" do
    for type <- ~w(stat chart heatmap) do
      block = %{"type" => type, "query" => %{}}
      doc = %{"blocks" => [block], "packs" => ["data-viz"]}
      assert {:error, [%{code: :value_not_allowed}]} = Validate.validate(doc)

      assert {:error, [%{code: :unknown_block_type}]} =
               Validate.validate(%{doc | "packs" => ["tasks"]})

      both = %{doc | "packs" => ["tasks", "data-viz"]}
      assert :ok = Validate.validate(both)

      assert {:error, [%{code: :wrong_field_type, path: "/blocks/0/query"}]} =
               Validate.validate(%{both | "blocks" => [%{block | "query" => false}]})
    end

    gauge = fn mode ->
      %{"packs" => ["data-viz"], "blocks" => [%{"type" => "gauge-list", "mode" => mode}]}
    end

    assert :ok = Validate.validate(gauge.("share"))
    assert {:error, [%{code: :value_not_allowed}]} = Validate.validate(gauge.("count"))
  end

  test "Agility binding is optional and needs a field, with optional mode and string fallback" do
    block = %{"type" => "heading"}
    binding = %{"field" => "article.title", "mode" => "text", "fallback" => "Untitled"}
    core = read(@spec_dir, "core")
    assert core["definitions"]["blocks"]["heading"]["properties"]["binding"]
    assert :ok = Validate.validate([block, Map.put(block, "binding", binding)])

    for invalid <- [
          %{},
          %{"field" => 7},
          %{"field" => "title."},
          %{"field" => "a.__proto__.x"},
          %{"field" => "constructor"},
          %{"field" => "title\n"},
          %{binding | "mode" => "bad"},
          %{binding | "fallback" => 1}
        ] do
      assert {:error, [_]} = Validate.validate([Map.put(block, "binding", invalid)])
    end
  end
end
