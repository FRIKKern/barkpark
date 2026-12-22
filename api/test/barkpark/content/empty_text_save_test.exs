defmodule Barkpark.Content.EmptyTextSaveTest do
  @moduledoc """
  task-e3b226e2f1f90700: a rich text whose words were all deleted is stored as
  `[]`. It stays that through a save beside it, and words typed in it are
  stored as blocks, at the top level, in an object and in a row, also where
  `:canonical_shape_writes` is off, as it is by default.

  Synchronous: it flips that application-wide flag.
  """
  use Barkpark.DataCase, async: false

  alias Barkpark.Content
  alias Barkpark.Content.{Forms, PortableText}

  @ds "empty-text"

  @note %{"name" => "note", "type" => "string"}
  @story %{"name" => "story", "type" => "richText"}
  @inside %{"type" => "composite", "fields" => [@note, @story]}

  @fields [
    %{"name" => "title", "type" => "string"},
    @note,
    @story,
    Map.put(@inside, "name", "object"),
    %{"name" => "rows", "type" => "arrayOf", "of" => @inside}
  ]
  @schema %{fields: @fields}

  defp content(:top, note, story), do: %{"note" => note, "story" => story}
  defp content(:object, note, story), do: %{"object" => content(:top, note, story)}

  defp content(:row, note, story),
    do: %{"rows" => [Map.put(content(:top, note, story), "_key", "a")]}

  setup do
    before = Application.get_env(:barkpark, :canonical_shape_writes)
    on_exit(fn -> Application.put_env(:barkpark, :canonical_shape_writes, before) end)

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "empty", "title" => "E", "visibility" => "public", "fields" => @fields},
        @ds
      )

    :ok
  end

  defp doc!(content) do
    id = "drafts.empty-#{System.unique_integer([:positive])}"
    attrs = %{"doc_id" => id, "title" => "T", "content" => content}
    {:ok, doc} = Content.upsert_document("empty", attrs, @ds)
    doc
  end

  defp save!(doc, content) do
    params = Map.put(post(content), "title", "T")
    {:ok, saved, _} = Forms.upsert_draft(doc, "empty", @schema, params, @ds, [])
    saved
  end

  # A list is posted as a map of its places.
  defp post(%{"rows" => [row]}), do: %{"rows" => %{"0" => row}}
  defp post(content), do: content

  for place <- [:top, :object, :row], flag <- [true, false] do
    @place place
    @flag flag

    test "#{place}, canonical writes #{flag}: emptied, saved beside, written in again" do
      Application.put_env(:barkpark, :canonical_shape_writes, @flag)
      hello = PortableText.from_html("<p>Hello</p>")
      emptied = save!(doc!(content(@place, "a", hello)), content(@place, "a", "<p><br></p>"))
      assert emptied.content == content(@place, "a", [])

      # What the page posts for it: as Chrome leaves it, or as it is drawn.
      beside =
        for {untouched, note} <- [{"<p><br></p>", "b"}, {"<p></p>", "c"}, {"", "d"}],
            reduce: emptied do
          doc ->
            saved = save!(doc, content(@place, note, untouched))
            assert saved.content == content(@place, note, [])
            saved
        end

      again = save!(beside, content(@place, "d", "<p>Again</p>"))
      assert again.content == content(@place, "d", PortableText.from_html("<p>Again</p>"))
    end
  end
end
