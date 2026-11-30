defmodule BarkparkWeb.Studio.TypeLabelsSchemaKeyTest do
  @moduledoc """
  A schema deleted or renamed mid-session leaves the Studio shell's picker
  words at the next click (task-eb3f076a4940da65). The shell stamped
  `data-type-labels` and `data-type-icons` once per workspace, project and
  dataset, so a deleted type kept its word, and a renamed one its old title,
  until a reload. Their key now holds the schema table's version
  (`EditorBuild.schema_version/1`, the per-callback memo the desk's tree
  key reads).
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content

  @dataset "production"
  @type_name "type_labels_key_note"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    schema(@type_name, "Label key notes")
    doomed = "type_labels_key_doomed_#{n}"
    renamed = "type_labels_key_renamed_#{n}"
    schema(doomed, "Doomed notes #{n}")
    schema(renamed, "Before notes #{n}")

    ids = for i <- 1..2, do: "tlk-#{i}-#{n}"

    for {id, i} <- Enum.with_index(ids, 1) do
      {:ok, _doc} =
        Content.create_document(@type_name, %{"doc_id" => id, "title" => "Label #{i}"}, @dataset)
    end

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio"

    raw = "type-labels-key-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "type-labels-key", @dataset, ~w(read write admin), ws.id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})

    {:ok, conn: conn, base: base, ids: ids, n: n, doomed: doomed, renamed: renamed}
  end

  defp schema(name, title) do
    {:ok, _schema} =
      Content.upsert_schema(
        %{
          "name" => name,
          "title" => title,
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )
  end

  defp labels(html) do
    [json] =
      html
      |> LazyHTML.from_document()
      |> LazyHTML.query("[data-type-labels]")
      |> LazyHTML.attribute("data-type-labels")

    Jason.decode!(json)
  end

  test "a type deleted or renamed mid-session leaves the pickers at the next click", ctx do
    {:ok, view, html} = live(ctx.conn, "#{ctx.base}/#{@type_name}")
    assert labels(html)[ctx.doomed] == "Doomed notes #{ctx.n}"
    assert labels(html)[ctx.renamed] == "Before notes #{ctx.n}"
    [a, b] = ctx.ids
    render_patch(view, "#{ctx.base}/#{@type_name}/#{a}")

    {:ok, _} = Content.delete_schema(ctx.doomed, @dataset)
    schema(ctx.renamed, "After notes #{ctx.n}")

    # The next click in the Studio: a patch to another document.
    after_click = labels(render_patch(view, "#{ctx.base}/#{@type_name}/#{b}"))

    refute Map.has_key?(after_click, ctx.doomed), "a deleted type keeps its picker word"

    assert after_click[ctx.renamed] == "After notes #{ctx.n}",
           "a renamed type keeps its old title"

    assert after_click[@type_name] == "Label key notes"
  end
end
