defmodule BarkparkWeb.Studio.PaperLockedFieldsTextTest do
  @moduledoc """
  task-9f7b847fa87630b4: how the paper editor names the fields a Desk lock
  refused. A path is named by its labels only when the reader may see every
  field on it, every step is a declared field Studio shows, and every field
  the path can mean has one label. Otherwise the message names no field.
  """
  use ExUnit.Case, async: true

  alias Barkpark.Content.{CallerContext, SchemaDefinition}
  alias BarkparkWeb.Studio.StudioLive.Shared.Paper.LockedFields

  @generic "This edit changes a locked field."

  defp text(paths, fields, caller \\ CallerContext.anonymous()),
    do: LockedFields.text(paths, %SchemaDefinition{fields: fields}, caller)

  defp field(name, title, extra \\ %{}),
    do: Map.merge(%{"name" => name, "title" => title, "type" => "string"}, extra)

  test "two fields with the same label are told apart by their path" do
    fields = [field("first", "Name"), field("second", "Name")]

    assert text(["first", "second"], fields) ==
             "These fields are locked: Name (first), Name (second)."
  end

  test "a nested field reads with its parent; a private parent hides it" do
    details = %{"name" => "details", "title" => "Details", "type" => "object"}
    fields = [Map.put(details, "fields", [field("fixed", "Fixed")])]
    assert text(["details.fixed"], fields) == "This field is locked: Details › Fixed."

    private = [Map.merge(hd(fields), %{"private" => true})]
    assert text(["details.fixed"], private) == @generic
    assert text(["details.fixed"], private, %CallerContext{is_admin: true}) =~ "Details › Fixed"
  end

  test "an array path names the member field only when every member agrees" do
    member = fn name, fixed_label, more ->
      %{"name" => name, "type" => "object", "fields" => [field("fixed", fixed_label) | more]}
    end

    entries = %{
      "name" => "entries",
      "title" => "Entries",
      "type" => "arrayOf",
      "of" => [member.("a", "Fixed A", [field("alpha", "Alpha")]), member.("b", "Fixed B", [])]
    }

    assert text(["entries.fixed", "entries.alpha"], [entries]) ==
             "This field is locked: Entries › Alpha."

    same = put_in(entries, ["of", Access.at(1), "fields"], [field("fixed", "Fixed A")])
    assert text(["entries.fixed"], [same]) == "This field is locked: Entries › Fixed A."
  end

  test "rich-text block and inline fields are named" do
    body = %{
      "name" => "body",
      "title" => "Body",
      "type" => "richText",
      "format" => "portableDoc",
      "blocks" => %{
        "of" => [%{"name" => "callout", "fields" => [field("tone", "Tone")]}],
        "inline" => [%{"name" => "marker", "fields" => [field("signature", "Signature")]}]
      }
    }

    assert text(["body.tone", "body.signature"], [body]) ==
             "These fields are locked: Body › Tone, Body › Signature."
  end

  test "a hidden, private or undeclared path names no field" do
    fields = [
      field("hidden_one", "Hidden one", %{"hidden" => true}),
      field("private_one", "Private one", %{"private" => true}),
      field("owner_one", "Owner one", %{"visibility" => "owner_only"}),
      field("shown", "Shown")
    ]

    assert text(["hidden_one", "private_one", "owner_one", "missing"], fields) == @generic
    assert text(["private_one", "shown"], fields) == "This field is locked: Shown."
  end
end
