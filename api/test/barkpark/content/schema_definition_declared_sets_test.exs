defmodule Barkpark.Content.SchemaDefinitionDeclaredSetsTest do
  use ExUnit.Case, async: true

  alias Barkpark.Content.SchemaDefinition

  # A field naming a fieldset or group the schema does not declare was stored
  # silently: the desk drew it on its own, or on no tab.
  defp changeset(attrs, base \\ %SchemaDefinition{}) do
    SchemaDefinition.changeset(
      base,
      Map.merge(%{"name" => "post", "title" => "Post", "dataset" => "sd_sets"}, attrs)
    )
  end

  defp errors(cs, key), do: for({^key, {msg, _}} <- cs.errors, do: msg)

  test "a field naming an undeclared fieldset is refused, naming both" do
    cs =
      changeset(%{
        "fieldsets" => [%{"name" => "size", "title" => "Size"}],
        "fields" => [%{"name" => "width", "type" => "number", "fieldset" => "sizee"}]
      })

    refute cs.valid?
    assert [msg] = errors(cs, :fields)
    assert msg =~ ~s("width")
    assert msg =~ ~s(the fieldset "sizee" is not declared)
    assert msg =~ ~s(declared: "size")
  end

  test "a group list naming one undeclared group is refused" do
    cs =
      changeset(%{
        "groups" => [%{"name" => "seo", "title" => "SEO"}],
        "fields" => [%{"name" => "slug", "type" => "string", "group" => ["seo", "x"]}]
      })

    refute cs.valid?
    assert [msg] = errors(cs, :fields)
    assert msg =~ ~s("slug": the group "x" is not declared)
    refute msg =~ ~s(group "seo" is not)
  end

  test "a group named when the schema declares none is refused" do
    cs = changeset(%{"fields" => [%{"name" => "title", "type" => "string", "group" => "meta"}]})

    assert [msg] = errors(cs, :fields)
    assert msg =~ ~s(the group "meta" is not declared)
    assert msg =~ "none are declared"
  end

  test "a fieldset or group declared twice is refused" do
    cs =
      changeset(%{
        "fieldsets" => [%{"name" => "size"}, %{"name" => "size"}],
        "groups" => [%{"name" => "seo"}, %{"name" => "seo"}],
        "fields" => [%{"name" => "title", "type" => "string"}]
      })

    assert [fs] = errors(cs, :fieldsets)
    assert fs =~ ~s(the fieldset name "size" is declared 2 times)
    assert [g] = errors(cs, :groups)
    assert g =~ ~s(the group name "seo" is declared 2 times)
  end

  test "declared names pass, as a string or a list" do
    cs =
      changeset(%{
        "fieldsets" => [%{"name" => "size"}],
        "groups" => [%{"name" => "content"}, %{"name" => "seo"}],
        "fields" => [
          %{"name" => "width", "type" => "number", "fieldset" => "size", "group" => "content"},
          %{"name" => "slug", "type" => "string", "group" => ["content", "seo"]},
          %{"name" => "body", "type" => "text"}
        ]
      })

    assert cs.valid?, inspect(cs.errors)
  end

  test "an object's subfields may name the object's own groups" do
    cs =
      changeset(%{
        "fields" => [
          %{
            "name" => "seo",
            "type" => "composite",
            "groups" => [%{"name" => "g"}],
            "fields" => [%{"name" => "a", "type" => "string", "group" => "g"}]
          }
        ]
      })

    assert errors(cs, :fields) == []
  end

  test "an update that does not change fields passes, even over a stored typo" do
    stored = %SchemaDefinition{
      name: "post",
      title: "Post",
      dataset: "sd_sets",
      fieldsets: [%{"name" => "size"}],
      fields: [%{"name" => "width", "type" => "number", "fieldset" => "sizee"}]
    }

    cs = changeset(%{"title" => "Posts"}, stored)

    assert cs.valid?, inspect(cs.errors)
  end
end
