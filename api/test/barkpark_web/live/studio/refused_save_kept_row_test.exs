defmodule BarkparkWeb.Studio.RefusedSaveKeptRowTest do
  @moduledoc """
  A refused save on the desk, in an object with a list of words that also
  stores an object or a list (task-eb6e84726ef478a2). That row has no input: the
  page posts it back as its JSON, and `KeptRows` lets no other row through than
  the one the form holds. A word refused beside it is kept in the form. An
  emptied one is a clear, and the stored value is put back.

  Each post goes through `KeptRows` and then `RefusedSave`, as an autosave's does.
  """
  use ExUnit.Case, async: true

  alias BarkparkWeb.Studio.StudioLive.KeptRows
  alias BarkparkWeb.Studio.StudioLive.RefusedSave

  @object %{"_key" => "n1", "_type" => "old", "deep" => %{"n" => 1}, "word" => "kept"}
  @rows [
    object: @object,
    list: ["x", ["y"]],
    # Rows with a `_json` of their own, which is no row's JSON.
    own: %{"_json" => "hello"},
    own_keyed: %{"_key" => "k1", "_json" => "hello"},
    own_json: %{"_json" => ~s({"a":1})},
    own_inside: [%{"_json" => "hello"}, "a"]
  ]

  defp schema(of) do
    field = &%{"name" => &1, "title" => &1, "type" => "string"}
    notes = %{"name" => "notes", "title" => "Notes", "type" => "arrayOf", "of" => of}
    fields = [field.("word"), field.("_json"), notes]
    %{fields: [%{"name" => "meta", "title" => "Meta", "type" => "composite", "fields" => fields}]}
  end

  # A refused autosave of `meta`: `stored` is what the document held as it was
  # read, `form` what the form holds now.
  defp refused(stored, posted, opts \\ []) do
    schema = schema(opts[:of] || %{"type" => "string"})
    form = %{"title" => "T", "meta" => opts[:form] || stored}
    params = %{"doc" => %{"meta" => posted}}

    params =
      if opts[:built], do: params, else: KeptRows.only_stored(params, form, params, schema)

    socket = %Phoenix.LiveView.Socket{
      assigns: %{
        __changed__: %{},
        desk_base: "/desk",
        editor_doc: %{
          doc_id: "drafts.d",
          type: "t",
          title: "T",
          content: %{"meta" => stored},
          rev: "1",
          updated_at: nil
        },
        editor_type: "t",
        editor_schema: schema,
        editor_form: form,
        save_status: "Saved"
      }
    }

    refuse = fn socket, _params, _trigger -> RefusedSave.failed(socket, "Save failed", "no") end

    out =
      socket
      |> RefusedSave.target(["meta"], ["meta", "word"])
      |> RefusedSave.write(params["doc"], :change, refuse)

    {RefusedSave.keys(out), RefusedSave.clears(out), out.assigns.editor_form["meta"]}
  end

  defp meta(word, row), do: %{"word" => word, "notes" => [row, "a"]}
  defp json(row), do: %{"_json" => Jason.encode!(row)}

  for {what, row} <- @rows do
    @row row

    test "a word refused beside a stored row (#{what}) is kept, and marked as not saved" do
      assert {["meta"], [], form} = refused(meta("one", @row), meta("two", json(@row)))
      assert form == meta("two", @row)

      # The same in a change the server built, which holds the row itself.
      assert {["meta"], [], _} = refused(meta("one", @row), meta("two", @row), built: true)
    end

    test "a word emptied beside a stored row (#{what}) is put back" do
      stored = meta("one", @row)
      assert {[], ["meta"], ^stored} = refused(stored, meta("", json(@row)))
    end
  end

  # Whatever a post says of the row, the form keeps the one it holds.
  for text <- [~s({}), ~s(null), ~s(7), ~s([1]), ~s({"word":), ~s({"_key":"n1","word":""})] do
    @text text

    test "JSON that is not the row, #{text}, changes neither the row nor what becomes of the word" do
      posted = meta("two", %{"_json" => @text})
      assert {["meta"], [], form} = refused(meta("one", @object), posted)
      assert form == meta("two", @object)
    end
  end

  test "another editor took a key out of the row meanwhile: the word is kept, beside theirs" do
    theirs = Map.delete(@object, "word")
    posted = meta("two", json(theirs))
    assert {["meta"], [], form} = refused(meta("one", @object), posted, form: meta("one", theirs))
    assert form == meta("two", theirs)
  end

  test "a plain word of the same list emptied is put back" do
    stored = meta("one", @object)
    posted = %{"word" => "one", "notes" => [json(@object), ""]}
    assert {[], ["meta"], ^stored} = refused(stored, posted)
  end

  test "a change the server built that takes a key, or the words, out of the row is a clear" do
    stored = meta("one", @object)
    posted = meta("two", Map.delete(@object, "word"))
    assert {[], ["meta"], ^stored} = refused(stored, posted, built: true)

    own = meta("one", %{"_json" => "hello"})
    assert {[], ["meta"], ^own} = refused(own, meta("two", %{"_json" => ""}), built: true)
  end

  test "an object with a `_json` of its own and another key emptied" do
    for own <- ["x", %{"a" => 1}, [1]] do
      stored = %{"word" => "one", "_json" => own}
      assert {[], ["meta"], ^stored} = refused(stored, %{stored | "word" => ""}, built: true)
    end
  end

  # A list of objects with fields, one of them named `_json`: its rows have
  # inputs, and their text can be taken away.
  describe "a row of fields" do
    @row %{"_key" => "r1", "word" => "w", "_json" => "hello"}

    defp of_fields do
      field = &%{"name" => &1, "title" => &1, "type" => "string"}
      fields = [field.("word"), field.("_json")]
      %{"type" => "composite", "name" => "row", "fields" => fields}
    end

    for {what, change} <- [
          emptied: Macro.escape(%{@row | "word" => ""}),
          edited: Macro.escape(%{@row | "word" => "new"})
        ] do
      test "with its word #{what} on the page: the stored row stays in the form" do
        stored = meta("one", @row)
        posted = meta("one", unquote(change))
        assert {_, _, ^stored} = refused(stored, posted, of: of_fields())
      end
    end

    test "with a `_json` that is no text, and its word emptied" do
      stored = meta("one", %{@row | "_json" => [1]})
      posted = meta("one", %{@row | "_json" => [1], "word" => ""})
      assert {[], ["meta"], ^stored} = refused(stored, posted, of: of_fields())
    end

    for text <- ["hello", "world", ~s({"a":1})] do
      @text text
      test "posted by the server without its word, with the `_json` #{text}" do
        for of <- [of_fields(), %{"type" => "string"}] do
          stored = meta("one", @row)
          posted = meta("one", %{"_json" => @text})
          assert {[], ["meta"], ^stored} = refused(stored, posted, of: of, built: true)
        end
      end
    end
  end

  # No such post passes `KeptRows`. Were there one, the stored row stands.
  for text <- [
        ~s({}),
        ~s(null),
        ~s(7),
        ~s([1]),
        ~s({"word":),
        ~s({"_key":"n1","word":""}),
        ~s([{"_json":"{}"}])
      ] do
    @text text

    test "past `KeptRows`, JSON that is not the row, #{text}, is a clear" do
      stored = meta("one", @object)
      posted = meta("two", %{"_json" => @text})
      assert {[], ["meta"], ^stored} = refused(stored, posted, built: true)
    end
  end
end
