defmodule Barkpark.Content.SchemaDefinitionDeclaredSetsTest do
  @moduledoc """
  A field naming a fieldset or group its schema does not declare is refused
  at schema apply (`SchemaDefinition.DeclaredSets`), as Sanity's schema
  validator refuses it. Before, the typo was stored: the desk drew the field
  on its own and the group tab never showed.
  """

  use BarkparkWeb.ConnCase, async: true

  alias Barkpark.Auth
  alias Barkpark.Content.SchemaDefinition

  @admin_token "barkpark-dev-token-schema-declared-sets"

  defp changeset(attrs, row \\ %SchemaDefinition{}) do
    SchemaDefinition.changeset(row, Map.merge(%{"name" => "poster", "title" => "Poster"}, attrs))
  end

  defp messages(cs), do: for({:fields, {msg, _}} <- cs.errors, do: msg)

  test "a fieldset the schema does not declare is refused, naming both" do
    cs =
      changeset(%{
        "fieldsets" => [%{"name" => "size", "title" => "Size"}],
        "fields" => [%{"name" => "width", "type" => "number", "fieldset" => "sizee"}]
      })

    refute cs.valid?
    assert [msg] = messages(cs)
    assert msg =~ ~s("width")
    assert msg =~ ~s(fieldset "sizee" is not declared)
    assert msg =~ ~s("size")
  end

  test "a group list naming one undeclared group is refused for that one" do
    cs =
      changeset(%{
        "groups" => [%{"name" => "seo", "title" => "SEO"}],
        "fields" => [%{"name" => "title", "type" => "string", "group" => ["seo", "x"]}]
      })

    refute cs.valid?
    assert [msg] = messages(cs)
    assert msg =~ ~s(group "x" is not declared)
    refute msg =~ ~s(group "seo" is not)
  end

  test "a group named with no groups declared is refused" do
    cs = changeset(%{"fields" => [%{"name" => "title", "type" => "string", "group" => "seo"}]})

    assert [msg] = messages(cs)
    assert msg =~ "the schema declares no groups"
  end

  test "a fieldset or group name declared twice is refused" do
    cs =
      changeset(%{
        "fieldsets" => [%{"name" => "size"}, %{"name" => "size"}],
        "groups" => [%{"name" => "seo"}, %{"name" => "seo"}],
        "fields" => [%{"name" => "title", "type" => "string"}]
      })

    msg = Enum.join(messages(cs), "\n")
    assert msg =~ ~s(fieldset "size" is declared 2 times)
    assert msg =~ ~s(group "seo" is declared 2 times)
  end

  test "declared names pass, as one group, a list, a fieldset, or none" do
    cs =
      changeset(%{
        "fieldsets" => [%{"name" => "size"}],
        "groups" => [%{"name" => "seo"}, %{"name" => "meta"}],
        "fields" => [
          %{"name" => "title", "type" => "string", "group" => "seo"},
          %{"name" => "both", "type" => "string", "group" => ["seo", "meta"]},
          %{"name" => "width", "type" => "number", "fieldset" => "size", "group" => "meta"},
          %{"name" => "plain", "type" => "string"}
        ]
      })

    assert cs.valid?, inspect(cs.errors)
  end

  test "an update that does not change fields, fieldsets or groups passes" do
    stored = %SchemaDefinition{
      name: "poster",
      title: "Poster",
      fields: [%{"name" => "width", "type" => "number", "fieldset" => "sizee"}],
      fieldsets: [%{"name" => "size"}]
    }

    cs = SchemaDefinition.changeset(stored, %{"title" => "Posters"})

    assert cs.valid?, inspect(cs.errors)
  end

  test "POST /v1/schemas answers 422 naming the undeclared fieldset" do
    Auth.create_token(@admin_token, "dev", "schema-declared-sets-test", ~w(read write admin))

    resp =
      scoped_conn()
      |> put_req_header("authorization", "Bearer " <> @admin_token)
      |> put_req_header("content-type", "application/json")
      |> post(
        ~p"/v1/schemas/test",
        Jason.encode!(%{
          "name" => "ds_poster",
          "title" => "Poster",
          "fieldsets" => [%{"name" => "size", "title" => "Size"}],
          "fields" => [%{"name" => "width", "type" => "number", "fieldset" => "sizee"}]
        })
      )

    assert resp.status == 422
    assert resp.resp_body =~ "sizee"
  end
end
