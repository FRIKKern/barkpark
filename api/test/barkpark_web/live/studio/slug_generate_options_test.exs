defmodule BarkparkWeb.Studio.SlugGenerateOptionsTest do
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.TenancyFixtures
  alias BarkparkWeb.EditorPost

  @dataset "production"
  @type_name "slug_options_post"
  @fixture Path.expand("../../../fixtures/slugify-nb-cases.json", __DIR__)
  @external_resource @fixture
  %{"cases" => cases, "maxLength" => fixture_limit} = @fixture |> File.read!() |> Jason.decode!()
  @cases cases
  @fixture_limit fixture_limit

  setup %{conn: conn} do
    {workspace, project} = TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: workspace.id, project_id: project.id]
    raw = "slug-options-" <> Ecto.UUID.generate()

    {:ok, _} =
      Auth.create_token(raw, "slug-options", @dataset, ~w(read write admin), workspace.id)

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Post",
          "visibility" => "public",
          "fields" => [
            %{"name" => "name", "title" => "Name", "type" => "string"},
            slug_field("slug", %{"slugify" => "nb", "maxLength" => 20}),
            slug_field("fixture_slug", %{"slugify" => "nb", "maxLength" => @fixture_limit}),
            slug_field("default_limit", %{"slugify" => "nb"}),
            slug_field("zero_limit", %{"slugify" => "nb", "maxLength" => 0}),
            slug_field("default_slug", %{}),
            slug_field("unknown_table", %{"slugify" => "unknown", "maxLength" => 10})
          ]
        },
        @dataset,
        scope
      )

    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})
    base = "/w/#{workspace.slug}/p/#{project.slug}/d/#{@dataset}/studio"
    {:ok, conn: conn, base: base, scope: scope}
  end

  test "Classic Generate matches the Norwegian slug fixture at 20 and 96 characters", context do
    actual =
      @cases
      |> Enum.with_index()
      |> Enum.map(fn {%{"in" => source}, index} ->
        view = open_classic(context, "case-#{index}", source)
        {source, generate(view, "slug"), generate(view, "fixture_slug")}
      end)

    expected =
      Enum.map(@cases, fn %{"in" => source, "out" => slug} ->
        {source, slug |> String.slice(0, 20) |> String.trim_trailing("-"), slug}
      end)

    assert actual == expected
  end

  test "Norwegian Generate defaults to 200 and trims a hyphen at the cutoff", context do
    source = String.duplicate("A", 199) <> " Å"
    view = open_classic(context, "default-length", source)

    assert generate(view, "default_limit") == String.duplicate("a", 199)
  end

  test "Norwegian Generate normalizes compatibility characters and allows a zero limit",
       context do
    view = open_classic(context, "edge", "ﬃ ① A\u1AB0Z")

    assert generate(view, "zero_limit") == ""
    assert generate(view, "slug") == "ffi-1-a-z"
  end

  test "Generate keeps the existing transliteration for the default and unknown tables",
       context do
    view = open_classic(context, "fallback", "Straße lang")

    assert generate(view, "default_slug") == "strasse-lang"
    assert generate(view, "unknown_table") == "strasse"
  end

  test "Desk Generate uses the same Norwegian table and limit", context do
    id = "desk-slug"
    create_document!(context, id, "Én Straße med sirkulære materialer")
    {:ok, view, _html} = live(context.conn, "#{context.base}/_desk/#{@type_name};#{id}")
    render_async(view)

    assert generate(view, "slug") == "en-stra-e-med-sirkul"
  end

  defp slug_field(name, options) do
    %{
      "name" => name,
      "title" => name,
      "type" => "slug",
      "options" => Map.put(options, "source", "name")
    }
  end

  defp open_classic(context, id, source) do
    create_document!(context, id, source)
    {:ok, view, _html} = live(context.conn, "#{context.base}/#{@type_name}/#{id}")
    view
  end

  defp create_document!(context, id, source) do
    {:ok, _} =
      Content.upsert_document(
        @type_name,
        %{
          "doc_id" => id,
          "title" => "Post",
          "status" => "published",
          "content" => %{
            "name" => source,
            "slug" => "previous",
            "fixture_slug" => "previous",
            "zero_limit" => "previous"
          }
        },
        @dataset,
        Keyword.put(context.scope, :source, :api)
      )
  end

  defp generate(view, field) do
    button = element(view, ~s(button[phx-click="slug-generate"][phx-value-field="#{field}"]))
    html = EditorPost.press_on(view, button)

    [value] =
      html
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(~s(input[name="doc[#{field}]"]))
      |> LazyHTML.attribute("value")

    value
  end
end
