defmodule BarkparkWeb.Studio.LocalizedArrayIdsTest do
  @moduledoc """
  An array of localizedText draws each row's language inputs with their own
  ids. The rows took their ids from the field's name alone, so every row
  drew `f-locs[item]-nob`: the page held the same id twice, LiveViewTest
  refused it, and a browser patch could land in the wrong row.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy

  @dataset "production"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "locarr_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "LocArr #{type}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "locs",
              "title" => "Locs",
              "type" => "arrayOf",
              "of" => %{"type" => "localizedText", "languages" => ["nob", "eng"]}
            }
          ]
        },
        @dataset
      )

    id = "locarr-#{n}"

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => id,
          "title" => "Here",
          "locs" => [%{"nob" => "Hei", "eng" => "Hi"}, %{"nob" => "Ha det", "eng" => "Bye"}]
        },
        @dataset
      )

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "locarr-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "locarr", @dataset, ~w(read write admin), ws_id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})
    root = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio"

    {:ok, conn: conn, desk: "#{root}/_desk/#{type};#{id}", studio: "#{root}/#{type}/#{id}"}
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  defp open(c, :studio) do
    {:ok, view, _html} = live(c.conn, c.studio)
    view
  end

  defp open(c, :desk) do
    {:ok, view, _html} = live(c.conn, c.desk)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)
    view
  end

  defp ids(html), do: for([_, id] <- Regex.scan(~r/\sid="([^"]+)"/, html), do: id)

  defp input_ids(html) do
    for [_, id] <- Regex.scan(~r/<(?:textarea|input)\b[^>]*\sid="([^"]+)"/, html), do: id
  end

  test "two localizedText rows mount with distinct input ids", c do
    for where <- [:studio, :desk] do
      form = if where == :desk, do: "[data-pane-editing] #editor-form", else: "#editor-form"
      html = c |> open(where) |> element(form) |> render()

      assert html =~ ~s(name="doc[locs][0].nob"), "#{where}: row 0 not drawn"
      assert html =~ ~s(name="doc[locs][1].nob"), "#{where}: row 1 not drawn"

      inputs = input_ids(html)
      assert length(inputs) == length(Enum.uniq(inputs)), "#{where}: #{inspect(inputs)}"

      dupes = html |> ids() |> Enum.frequencies() |> Enum.filter(fn {_id, n} -> n > 1 end)
      assert dupes == [], "#{where}: an id twice: #{inspect(dupes)}"
    end
  end
end
