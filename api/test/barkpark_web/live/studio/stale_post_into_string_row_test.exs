defmodule BarkparkWeb.Studio.StalePostIntoStringRowTest do
  @moduledoc """
  task-594d92cb0de811d8 (#26259): page A draws a list of strings whose row 1
  holds a stored object, posted back as `[_json]` (or with a `_key`). B saves
  the list so row 1 is a string. A's old post then wrote into that string:
  `Path.put_value_at/3` raised `BadMapError`, the LiveView died and A's edit
  of another field in the same post was lost. Now the leaf is skipped, the
  view lives and A's other field is saved.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText

  alias Barkpark.Content

  @moduletag :studio_live

  @obj %{"_key" => "k1", "v" => "x"}

  setup %{conn: conn} do
    c = setup_doc(conn)
    type = c.type <> "-strs"
    str = %{"type" => "string"}

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "String lists",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "tags", "title" => "Tags", "type" => "arrayOf", "of" => str},
            %{
              "name" => "box",
              "title" => "Box",
              "type" => "composite",
              "fields" => [
                %{"name" => "label", "title" => "Label", "type" => "string"},
                %{"name" => "inner", "title" => "Inner", "type" => "arrayOf", "of" => str}
              ]
            }
          ]
        },
        "production"
      )

    id = c.id <> "-strs"

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => id,
          "title" => "T0",
          "content" => %{
            "tags" => ["a", @obj],
            "box" => %{"label" => "l0", "inner" => ["a", @obj]}
          }
        },
        "production"
      )

    {:ok, Map.merge(c, %{type: type, id: id})}
  end

  defp open_strs(c, surface) do
    path =
      case surface do
        :desk -> "#{c.root}/_desk/#{c.type};#{c.id}"
        :studio -> "#{c.root}/#{c.type}/#{c.id}"
      end

    {:ok, view, _html} = live(c.conn, path)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  # B's save: row 1 of both lists is now a string.
  defp b_saves_strings(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, "production")

    content =
      doc.content
      |> Map.put("tags", ["a", "s"])
      |> put_in(["box", "inner"], ["a", "s"])

    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => doc.title, "content" => content},
        "production"
      )
  end

  # A's old post, exactly these fields, as a browser encodes them.
  defp in_flight(view, how, target, fields) do
    %{editor_doc: d, dataset: ds} = :sys.get_state(view.pid).socket.assigns

    params =
      fields
      |> URI.encode_query()
      |> Plug.Conn.Query.decode()
      |> Map.merge(%{
        "_bp_doc" => BarkparkWeb.Studio.StudioLive.PostIdentity.value(ds, d.type, d.doc_id),
        "_target" => [target]
      })

    render_hook(view, if(how == :auto, do: "autosave", else: "save"), params)
  end

  @json Jason.encode!(@obj)

  @posts %{
    nested_json: {"doc[box].label", %{"doc[box].inner[1][_json]" => @json}},
    nested_key:
      {"doc[box].label", %{"doc[box].inner[1]._key" => "k1", "doc[box].inner[1].v" => "x"}},
    top_json: {"doc[box].label", %{"doc[tags][1][_json]" => @json}},
    top_key: {"doc[box].label", %{"doc[tags][1]._key" => "k1", "doc[tags][1].v" => "x"}}
  }

  for surface <- [:desk, :studio], how <- [:auto, :save], {name, _} <- @posts do
    @tag timeout: 120_000
    test "#{surface} #{how} #{name}: stale post into a row now a string: view lives, label saved",
         c do
      {target, row} = @posts[unquote(name)]
      a = open_strs(c, unquote(surface))
      b_saves_strings(c)
      assert eventually(fn -> form(a)["box"]["inner"] == ["a", "s"] end)

      fields =
        Map.merge(row, %{
          "doc[title]" => "T0",
          "doc[tags][0]" => "a",
          "doc[box].inner[0]" => "a",
          "doc[box].label" => "A's label"
        })

      in_flight(a, unquote(how), target, fields)

      assert Process.alive?(a.pid), "the LiveView died"
      assert render(a) =~ "editor-form"

      assert eventually(fn -> stored(c)["box"]["label"] == "A's label" end),
             "A's label lost: #{inspect(stored(c))}"

      assert stored(c)["box"]["inner"] == ["a", "s"], "B's string row lost"
    end
  end
end
