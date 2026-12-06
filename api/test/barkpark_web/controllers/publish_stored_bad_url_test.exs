defmodule BarkparkWeb.PublishStoredBadUrlTest do
  @moduledoc """
  A document ALREADY STORED with a url field that is not an absolute http or
  https address (a row written before publish checked it) is refused when it
  is published over the API: 422 `validation_failed`, naming the field path,
  with the sentence the Studio's Validation panel shows for it. Saving the
  same row stays allowed.

  The row is inserted straight into the table, past every save-time check, so
  the test holds whatever a save may or may not check in the future.
  """
  use BarkparkWeb.ConnCase, async: true

  alias Barkpark.{Auth, Content, Repo, TenancyFixtures}
  alias Barkpark.Content.Document
  alias BarkparkWeb.Studio.Desk.ValidationPanel

  @dataset "test"
  @token "publish-stored-bad-url-token"
  @type_name "storedUrlSite"

  @schema %{
    "name" => @type_name,
    "title" => "Site",
    "visibility" => "public",
    "fields" => [
      %{"name" => "note", "title" => "Note", "type" => "string"},
      %{"name" => "homepage", "title" => "Homepage", "type" => "url"},
      %{
        "name" => "links",
        "title" => "Links",
        "type" => "arrayOf",
        "of" => %{"type" => "composite", "fields" => [%{"name" => "href", "type" => "url"}]}
      }
    ]
  }

  setup do
    {ws, proj} = TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: proj.id]
    Auth.create_token(@token, "w", @dataset, ["read", "write"], ws.id)
    {:ok, _} = Content.upsert_schema(@schema, @dataset, scope)
    {:ok, scope: scope}
  end

  # A draft row as it sits in the table, written without any save path.
  defp stored!(scope, content) do
    id = "stored-url-#{System.unique_integer([:positive])}"

    Repo.insert!(%Document{
      doc_id: "drafts." <> id,
      type: @type_name,
      dataset: @dataset,
      status: "draft",
      title: "Stored site",
      rev: "rev-#{id}",
      content: content,
      workspace_id: scope[:workspace_id],
      project_id: scope[:project_id]
    })

    id
  end

  defp mutate(mutation) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer #{@token}")
    |> put_req_header("content-type", "application/json")
    |> post("/v1/data/mutate/#{@dataset}", Jason.encode!(%{"mutations" => [mutation]}))
  end

  defp publish(id), do: mutate(%{"publish" => %{"id" => id, "type" => @type_name}})

  # What the Studio's Validation panel lists for the same content.
  defp studio(content) do
    ValidationPanel.problems(%{
      editor_doc: %{title: "Stored site", content: content},
      editor_schema: @schema
    })
  end

  test "a stored doc whose url is bad is refused on publish with 422 naming the field",
       %{scope: scope} do
    content = %{"homepage" => "not a url"}
    id = stored!(scope, content)

    resp = publish(id)

    assert resp.status == 422, resp.resp_body
    error = Jason.decode!(resp.resp_body)["error"]
    assert error["code"] == "validation_failed"
    assert error["details"] == %{"homepage" => ["Not a valid URL"]}

    assert [%{"path" => "/homepage", "code" => "url_invalid", "message" => "Not a valid URL"}] =
             error["findings"]

    # The same field and the same sentence as the Studio shows.
    assert [%{path: "homepage", title: "Homepage", message: "Not a valid URL", level: "error"}] =
             studio(content)

    # Nothing was published; the stored draft is untouched.
    assert {:error, :not_found} = Content.get_document(id, @type_name, @dataset, scope)
    {:ok, draft} = Content.get_document("drafts." <> id, @type_name, @dataset, scope)
    assert draft.content["homepage"] == "not a url"
  end

  test "a bad url inside a stored list row is refused with that row's path", %{scope: scope} do
    content = %{
      "links" => [
        %{"_key" => "l0", "href" => "https://example.com"},
        %{"_key" => "l1", "href" => "/relative"}
      ]
    }

    id = stored!(scope, content)

    resp = publish(id)

    assert resp.status == 422, resp.resp_body
    error = Jason.decode!(resp.resp_body)["error"]
    assert error["details"] == %{"links" => ["/links/1/href: Not a valid URL"]}
    assert [%{"path" => "/links/1/href", "message" => "Not a valid URL"}] = error["findings"]

    assert [%{path: ~s|links[_key=="l1"].href|, message: "Not a valid URL"}] = studio(content)
  end

  test "saving the stored doc stays allowed; publishing it still refuses", %{scope: scope} do
    id = stored!(scope, %{"homepage" => "ftp://example.com/"})

    saved =
      mutate(%{
        "patch" => %{"id" => id, "type" => @type_name, "set" => %{"note" => "edited"}}
      })

    assert saved.status == 200, saved.resp_body
    {:ok, draft} = Content.get_document("drafts." <> id, @type_name, @dataset, scope)
    assert draft.content["note"] == "edited"
    assert draft.content["homepage"] == "ftp://example.com/"

    resp = publish(id)
    assert resp.status == 422, resp.resp_body
    error = Jason.decode!(resp.resp_body)["error"]
    assert error["details"] == %{"homepage" => ["Does not match allowed protocols/schemes"]}
    assert [%{"path" => "/homepage", "code" => "url_scheme"}] = error["findings"]
  end
end
