defmodule BarkparkWeb.Studio.FieldPasteReferenceFormTest do
  @moduledoc """
  task-084d5e8471b6e403: an object pasted over another is written whole, so the
  save does not read its references against the stored ones. Each takes the form
  of the one it replaces: an object where an object is stored, else the id, which
  the save makes an object with `:canonical_shape_writes` on. Pure: no page, no store.
  """
  use ExUnit.Case, async: false

  alias Barkpark.Content.Forms
  alias BarkparkWeb.Studio.Desk.FieldClip
  alias BarkparkWeb.Studio.StudioLive.Handlers.FieldPaste

  @ref %{"name" => "ref", "type" => "reference", "refType" => "x"}
  @field %{
    "name" => "box",
    "type" => "composite",
    "fields" => [
      @ref,
      %{"name" => "words", "type" => "string"},
      %{"name" => "inner", "type" => "composite", "fields" => [@ref]}
    ]
  }

  @object %{"_ref" => "b", "_type" => "reference"}

  setup do
    before = Application.get_env(:barkpark, :canonical_shape_writes)
    on_exit(fn -> Application.put_env(:barkpark, :canonical_shape_writes, before) end)
  end

  defp clip(field, value) do
    Jason.encode!(%{
      "type" => "sanityClipboardItem",
      "barkpark" => %{
        "kind" => "field",
        "field" => %{"sig" => FieldClip.sig(field), "value" => value}
      }
    })
  end

  defp pasted(stored, field \\ @field) do
    value = %{
      "ref" => %{"_ref" => "b", "_weak" => true, "_key" => "evil"},
      "words" => "new",
      "inner" => %{"ref" => %{"_ref" => "b"}}
    }

    {:save, %{"doc" => doc, :bases => %{"box" => :whole}}} =
      FieldPaste.plan(field, stored, clip(field, value), fn "x", "b" -> true end)

    Forms.coerce_params(doc, %{name: "t", fields: [field]})["box"]
  end

  test "an object stays an object, an id an id, and a new one is the id" do
    was = %{"_ref" => "a", "_type" => "reference", "note" => "of the old"}

    for {stored, off} <- [
          {%{"ref" => was, "inner" => %{"ref" => was}}, @object},
          {%{"ref" => "a", "inner" => %{"ref" => "a"}}, "b"},
          {%{"words" => "old"}, "b"},
          {%{"ref" => nil, "inner" => "not an object"}, "b"},
          {nil, "b"}
        ],
        {on?, want} <- [{false, off}, {true, @object}] do
      Application.put_env(:barkpark, :canonical_shape_writes, on?)

      assert pasted(stored) == %{"ref" => want, "words" => "new", "inner" => %{"ref" => want}},
             "setting #{on?}: #{inspect(stored)}"
    end
  end

  # A strong one there would keep the document from being deleted.
  test "on a field declared weak, the object is weak" do
    weak = Map.put(@ref, "weak", true)

    field = %{
      @field
      | "fields" => [weak, %{"name" => "words", "type" => "string"}, List.last(@field["fields"])]
    }

    was = %{"ref" => %{"_ref" => "a", "_type" => "reference"}}

    for on? <- [false, true] do
      Application.put_env(:barkpark, :canonical_shape_writes, on?)
      assert pasted(was, field)["ref"] == Map.put(@object, "_weak", true)
    end
  end

  # The save reads it against the stored one, which keeps its own keys.
  test "a reference of the document is the id, as a choice of it is" do
    stored = %{"_ref" => "a", "_type" => "reference", "_weak" => true, "note" => "n"}

    for field <- [@ref, Map.put(@ref, "weak", true)] do
      assert {:save, %{"doc" => %{"ref" => "b"}}} =
               FieldPaste.plan(field, stored, clip(field, %{"_ref" => "b"}), fn "x", "b" ->
                 true
               end)
    end
  end
end
