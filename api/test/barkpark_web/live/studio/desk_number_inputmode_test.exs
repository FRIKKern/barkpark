defmodule BarkparkWeb.Studio.DeskNumberInputmodeTest do
  @moduledoc """
  #33599: on the Desk a whole-number field brings up the digit keyboard
  (`inputmode="numeric"`) and any other number field the one with a decimal
  point (`inputmode="decimal"`), at the top level, inside an object and as a
  row of a list. Whole number means `type: "integer"`, or a `number` whose
  rules say `precision: 0`.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Content}

  @dataset "production"
  @form "[data-pane-editing] #editor-form"

  setup %{conn: conn} do
    {ws, project} = Barkpark.TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: project.id]
    n = System.unique_integer([:positive])
    type = "num_mode_#{n}"
    whole = [%{"name" => "pages", "type" => "integer"}, rounded("rank")]
    decimal = [%{"name" => "price", "type" => "float"}, %{"name" => "weight", "type" => "number"}]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Number modes #{n}",
          "visibility" => "public",
          "fields" =>
            [%{"name" => "title", "type" => "string"}] ++
              whole ++
              decimal ++
              [
                %{"name" => "dims", "type" => "composite", "fields" => whole ++ decimal},
                %{"name" => "counts", "type" => "arrayOf", "of" => %{"type" => "integer"}},
                %{"name" => "scores", "type" => "arrayOf", "of" => %{"type" => "number"}}
              ]
        },
        @dataset,
        scope
      )

    nums = %{"pages" => 12, "rank" => 2, "price" => 9.5, "weight" => 1.25}

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => "nm-#{n}",
          "title" => "Numbers",
          "content" => Map.merge(nums, %{"dims" => nums, "counts" => [3], "scores" => [4.5]})
        },
        @dataset,
        scope
      )

    raw = "num-mode-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "num mode", @dataset, ~w(read write admin), ws.id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})
    root = "/w/#{ws.slug}/p/#{project.slug}/d/#{@dataset}/studio"
    {:ok, view, _} = live(conn, root <> "/_desk/#{type};nm-#{n}")
    render_async(view, 5_000)
    {:ok, view: view}
  end

  defp rounded(name),
    do: %{
      "name" => name,
      "type" => "number",
      "validation" => [%{"min" => 0}, %{"precision" => 0}]
    }

  defp mode(view, path) do
    html = view |> element(~s(#{@form} input[name="doc#{path}"])) |> render()
    [_, mode] = Regex.run(~r/inputmode="([a-z]+)"/, html) || [nil, nil]
    mode
  end

  test "top-level: an integer field is numeric, a decimal one decimal", %{view: view} do
    assert mode(view, "[pages]") == "numeric"
    assert mode(view, "[rank]") == "numeric"
    assert mode(view, "[price]") == "decimal"
    assert mode(view, "[weight]") == "decimal"
  end

  test "inside an object: the same split", %{view: view} do
    assert mode(view, "[dims].pages") == "numeric"
    assert mode(view, "[dims].rank") == "numeric"
    assert mode(view, "[dims].price") == "decimal"
    assert mode(view, "[dims].weight") == "decimal"
  end

  test "a list row: the same split", %{view: view} do
    assert mode(view, "[counts][0]") == "numeric"
    assert mode(view, "[scores][0]") == "decimal"
  end
end
