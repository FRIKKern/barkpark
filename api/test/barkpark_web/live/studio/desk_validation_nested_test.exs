defmodule BarkparkWeb.Studio.DeskValidationNestedTest do
  @moduledoc """
  The Validation panel's jump lands on the right input when arrays sit in
  array items and a row's object has a field of the row's field's name
  (task-a13f623e20a74131).

  A problem's path is the id of its input in the form (`ValidationPanel`).
  A row is named by its `_key` only when no other row of its array has that
  key; the form names a row with a shared key by its place (`ArrayField`'s
  `item_stem/4`), and so must the panel, or the jump finds no input.

  Every type and document a test reads is made in this setup.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy

  @dataset "production"
  @pane "[data-pane-editing]"
  @panel ~s(#{@pane} aside.inspector.validation[aria-label="Validation"])
  @inspect_param "inspect=sanity%2Fstructure%2Fvalidation"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "vn_#{n}"
    url = fn name, title -> %{"name" => name, "title" => title, "type" => "url"} end

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Nested #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "rows",
              "title" => "Rows",
              "type" => "arrayOf",
              "of" => %{
                "type" => "composite",
                "fields" => [
                  %{
                    "name" => "meta",
                    "title" => "Meta",
                    "type" => "composite",
                    "fields" => [url.("url", "Meta URL")]
                  },
                  url.("url", "URL"),
                  %{
                    "name" => "items",
                    "title" => "Items",
                    "type" => "arrayOf",
                    "of" => %{"type" => "composite", "fields" => [url.("url", "Item URL")]}
                  }
                ]
              }
            }
          ]
        },
        @dataset
      )

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"
    raw = "desk-validation-nested-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id

    {:ok, _} =
      Auth.create_token(raw, "desk-validation-nested", @dataset, ~w(read write admin), ws_id)

    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})

    {:ok, conn: conn, base: base, type: type, n: n}
  end

  defp open(c, name, content) do
    id = "vn-#{name}-#{c.n}"

    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> id, "title" => "Probe #{name}", "content" => content},
        @dataset
      )

    {:ok, view, _html} = live(c.conn, "#{c.base}/#{c.type};#{id},#{@inspect_param}")
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#{@pane} #editor-form") end)
    view
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  # Each problem's path, and the value of the input with that id ("" for none).
  defp landing(view) do
    html = render(view)
    doc = LazyHTML.from_document(html)

    for button <- doc |> LazyHTML.query("#{@panel} button.problem") |> Enum.to_list() do
      [path] = LazyHTML.attribute(button, "data-desk-problem")
      input = LazyHTML.query(doc, ~s(#{@pane} #editor-form input[id="#{escape(path)}"]))
      {path, input |> LazyHTML.attribute("value") |> List.first() || ""}
    end
  end

  defp escape(path), do: String.replace(path, ~s("), ~s(\\"))

  test "unique keys: each problem names its own input, in an inner array and beside a same-named field",
       c do
    view =
      open(c, "unique", %{
        "rows" => [
          %{
            "_key" => "r1",
            "meta" => %{"url" => "https://ok.example"},
            "url" => "https://fine.example",
            "items" => [
              %{"_key" => "i1", "url" => "https://ok.example"},
              %{"_key" => "i2", "url" => "bad two"}
            ]
          },
          %{"_key" => "r2", "meta" => %{"url" => "bad meta"}, "url" => "bad row", "items" => []}
        ]
      })

    assert landing(view) == [
             {~s(rows[_key=="r1"].items[_key=="i2"].url), "bad two"},
             {~s(rows[_key=="r2"].meta.url), "bad meta"},
             {~s(rows[_key=="r2"].url), "bad row"}
           ]
  end

  test "a key two rows share: the problem names its row by its place, as the form's ids do", c do
    view =
      open(c, "shared", %{
        "rows" => [
          %{
            "_key" => "d",
            "url" => "bad zero",
            "meta" => %{"url" => "https://ok.example"},
            "items" => []
          },
          %{
            "_key" => "d",
            "meta" => %{"url" => "https://ok.example"},
            "url" => "https://fine.example",
            "items" => [
              %{"_key" => "x", "url" => "https://ok.example"},
              %{"_key" => "x", "url" => "bad two"}
            ]
          }
        ]
      })

    # On main both paths said `_key=="d"`, naming no input: the jump fell
    # back to a row's preview, and for the inner item the outer row's.
    assert landing(view) == [
             {"rows[0].url", "bad zero"},
             {"rows[1].items[1].url", "bad two"}
           ]
  end

  test "a key shared in an inner array only: the outer row keeps its key", c do
    view =
      open(c, "inner", %{
        "rows" => [
          %{
            "_key" => "r1",
            "url" => "https://fine.example",
            "items" => [
              %{"_key" => "x", "url" => "bad one"},
              %{"_key" => "x", "url" => "https://ok.example"}
            ]
          }
        ]
      })

    assert landing(view) == [{~s(rows[_key=="r1"].items[0].url), "bad one"}]
  end

  # The jump's fallback when the field itself is not drawn. On main it took
  # the first `data-row-index` anywhere under the outer array (a row of an
  # inner array came first) and matched an input by a `-<name>` suffix no
  # desk id has. Then it counted rows around an input by the path's depth,
  # and a typed array draws each row twice (`li` > `details`), so a nested
  # typed path landed one level short (task-3a2317bfde518abc). It now walks
  # the path from the array, row by key or index, and a typed row counts
  # once. A source pin; the real-Chrome run is in the PR.
  test "the jump's fallback walks the path row by row, a typed row once" do
    js = File.read!(Application.app_dir(:barkpark, "priv/static/assets/bp-desk-validation.js"))

    assert js =~ "var row = rowOf(list, path) || outerRow(list, item);"
    assert js =~ ~s|rows[j].getAttribute("data-row-key") === step[2]|
    assert js =~ ~s|row.querySelector(":scope > .bp-array-row-body > details.bp-array-item")|
    assert js =~ "if (hit) next = own(rows[j]);"
    refute js =~ "around[depth - 1]"
    refute js =~ ~s|=== "-" + name|
  end

  # The walk finds a row by its `_key` on the `li` that holds it, in a typed
  # array and in an untyped array inside a typed item (where the form draws
  # the plain `li`, which had no key).
  test "a typed array's rows, and an array's rows inside a typed item, carry their keys", c do
    type = "vt_#{c.n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Typed #{c.n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "parts",
              "title" => "Parts",
              "type" => "arrayOf",
              "of" => [
                %{
                  "name" => "group",
                  "title" => "Group",
                  "type" => "composite",
                  "fields" => [
                    %{"name" => "name", "title" => "Name", "type" => "string"},
                    %{
                      "name" => "items",
                      "title" => "Items",
                      "type" => "arrayOf",
                      "of" => %{
                        "type" => "composite",
                        "fields" => [%{"name" => "url", "title" => "URL", "type" => "url"}]
                      }
                    }
                  ]
                },
                %{
                  "name" => "plain",
                  "title" => "Plain",
                  "type" => "composite",
                  "fields" => [%{"name" => "text", "title" => "Text", "type" => "string"}]
                }
              ]
            }
          ]
        },
        @dataset
      )

    view =
      open(%{c | type: type}, "typed", %{
        "parts" => [
          %{"_key" => "p0", "_type" => "plain", "text" => "t"},
          %{
            "_key" => "p1",
            "_type" => "group",
            "name" => "g",
            "items" => [
              %{"_key" => "i0", "url" => "bad item"},
              %{"_key" => "i1", "url" => "https://x.test"}
            ]
          }
        ]
      })

    group = ~s(#{@pane} li[data-row-index="1"][data-row-key="p1"])
    assert has_element?(view, "#{group} > .bp-array-row-body > details.bp-array-item")
    assert has_element?(view, ~s(#{group} li[data-row-index="0"][data-row-key="i0"]))
    assert has_element?(view, ~s(#{group} li[data-row-index="1"][data-row-key="i1"]))
  end
end
