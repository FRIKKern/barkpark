defmodule BarkparkWeb.Studio.RefusedSaveKeptRowTest do
  @moduledoc """
  A refused save on the desk, in an object with a list of words that also
  stores an object or a list (task-80969198796a51dd). The page posts that row
  back as its JSON (`KeptRows`), and the save asks whether the change took text
  away (`RefusedSave`): a word refused beside an untouched row is kept in the
  form, a refused clear puts the stored value back.
  """
  use ExUnit.Case, async: true

  alias BarkparkWeb.Studio.StudioLive.RefusedSave

  @object %{"_key" => "n1", "_type" => "old", "deep" => %{"n" => 1}, "word" => "kept"}
  @list ["x", ["y"]]

  defp schema do
    word = %{"name" => "word", "title" => "Word", "type" => "string"}
    notes = %{"name" => "notes", "type" => "arrayOf", "of" => %{"type" => "string"}}

    %{
      fields: [
        %{
          "name" => "meta",
          "title" => "Meta",
          "type" => "composite",
          "fields" => [word, %{word | "name" => "_json"}, notes]
        }
      ]
    }
  end

  # A refused autosave of `meta`, stored as `stored`.
  defp refused(stored, posted) do
    content = %{"meta" => stored}
    doc = %{doc_id: "drafts.d", type: "t", title: "T", content: content, rev: "1"}

    socket = %Phoenix.LiveView.Socket{
      assigns: %{
        __changed__: %{},
        desk_base: "/desk",
        editor_doc: Map.put(doc, :updated_at, nil),
        editor_type: "t",
        editor_schema: schema(),
        editor_form: Map.put(content, "title", "T"),
        save_status: "Saved"
      }
    }

    refuse = fn socket, _params, _trigger -> RefusedSave.failed(socket, "Save failed", "no") end

    out =
      socket
      |> RefusedSave.target(["meta"], ["meta", "word"])
      |> RefusedSave.write(%{"meta" => posted}, :change, refuse)

    {RefusedSave.keys(out), RefusedSave.clears(out), out.assigns.editor_form["meta"]}
  end

  defp json(row), do: %{"_json" => Jason.encode!(row)}

  for {what, row} <- [object: @object, list: @list] do
    @row row

    test "a word refused beside a stored #{what} is kept, and marked as not saved" do
      stored = %{"word" => "one", "notes" => [@row, "a"]}
      posted = %{"word" => "two", "notes" => [json(@row), "a"]}
      assert {["meta"], [], %{"word" => "two", "notes" => [@row, "a"]}} = refused(stored, posted)
    end

    test "a word emptied beside a stored #{what} is put back" do
      stored = %{"word" => "one", "notes" => [@row, "a"]}
      posted = %{"word" => "", "notes" => [json(@row), "a"]}
      assert {[], ["meta"], ^stored} = refused(stored, posted)
    end
  end

  test "another value in the row's JSON takes nothing away" do
    stored = %{"word" => "one", "notes" => [@object, "a"]}
    other = put_in(@object["deep"]["n"], 2)
    assert {["meta"], [], _} = refused(stored, %{stored | "notes" => [json(other), "a"]})
  end

  for {what, row, new} <- [
        {"a key gone", @object, json: Map.delete(@object, "word")},
        {"a value emptied", @object, json: %{@object | "word" => ""}},
        {"a value deep in it emptied", @object, json: %{@object | "deep" => %{"n" => nil}}},
        {"nothing left", @object, json: %{}},
        {"a list's word emptied", @list, json: ["", ["y"]]},
        {"no JSON", @object, text: "{\"word\":"},
        {"JSON of no row", @object, text: "null"}
      ] do
    @row row
    @new new

    test "a row posted with #{what} is a clear: the stored value is put back" do
      stored = %{"word" => "one", "notes" => [@row, "a"]}
      row = if @new[:text], do: %{"_json" => @new[:text]}, else: json(@new[:json])
      assert {[], ["meta"], ^stored} = refused(stored, %{stored | "notes" => [row, "a"]})
    end
  end

  test "an object with a `_json` of its own, and another key emptied, is a clear" do
    stored = %{"word" => "one", "_json" => "x"}
    assert {[], ["meta"], ^stored} = refused(stored, %{"word" => "", "_json" => "x"})
    assert {["meta"], [], %{"word" => "two"}} = refused(stored, %{stored | "word" => "two"})

    # Also where only the `_json` came.
    assert {[], ["meta"], ^stored} = refused(stored, %{"_json" => "x"})
  end
end
