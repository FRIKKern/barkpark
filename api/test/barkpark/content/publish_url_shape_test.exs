defmodule Barkpark.Content.PublishUrlShapeTest do
  @moduledoc """
  A url field holding a value that is not an absolute http or https address
  is refused on publish by the server, for every door, with the finding the
  Studio's Validation panel shows (`Content.TypeShape`). The draft still
  saves and keeps its value.
  """
  use Barkpark.DataCase, async: true

  alias Barkpark.Content

  @dataset "publish_url_shape_test"
  @type_name "site"

  setup do
    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Site",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "type" => "string"},
            %{"name" => "homepage", "type" => "url"},
            %{
              "name" => "links",
              "type" => "arrayOf",
              "of" => %{"type" => "composite", "fields" => [%{"name" => "href", "type" => "url"}]}
            }
          ]
        },
        @dataset
      )

    :ok
  end

  defp draft!(id, content) do
    {:ok, doc} =
      Content.create_document(
        @type_name,
        %{"doc_id" => id, "title" => "Site #{id}", "content" => content},
        @dataset
      )

    doc
  end

  test "a url field holding not-a-url is refused on publish" do
    draft!("s1", %{"homepage" => "not a url"})

    assert {:error, {:schema_validation_failed, errors, findings}} =
             Content.publish_document("s1", @type_name, @dataset)

    assert errors == %{"homepage" => ["Not a valid URL"]}
    assert [%{path: "/homepage", code: :url_invalid}] = findings

    assert {:error, :not_found} = Content.get_document("s1", @type_name, @dataset)
    assert {:ok, draft} = Content.get_document("drafts.s1", @type_name, @dataset)
    assert draft.content["homepage"] == "not a url"
  end

  test "another scheme, and a bad url inside a list row, are refused too" do
    draft!("s2", %{
      "homepage" => "ftp://example.com/",
      "links" => [%{"href" => "https://example.com"}, %{"href" => "/relative"}]
    })

    assert {:error, {:schema_validation_failed, errors, _findings}} =
             Content.publish_document("s2", @type_name, @dataset)

    assert errors["homepage"] == ["Does not match allowed protocols/schemes"]
    assert errors["links"] == ["/links/1/href: Not a valid URL"]
  end

  test "an absolute http or https url, an empty one and an absent one publish" do
    draft!("s3", %{"homepage" => "https://example.com/a?b=c", "links" => [%{"href" => ""}]})
    assert {:ok, _} = Content.publish_document("s3", @type_name, @dataset)

    draft!("s4", %{"homepage" => "http://example.com:8080"})
    assert {:ok, _} = Content.publish_document("s4", @type_name, @dataset)

    draft!("s5", %{})
    assert {:ok, _} = Content.publish_document("s5", @type_name, @dataset)
  end
end
