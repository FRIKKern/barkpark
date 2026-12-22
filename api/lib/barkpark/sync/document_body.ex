defmodule Barkpark.Sync.DocumentBody do
  @moduledoc """
  The body server sync writes a document with: its fields under `content`.

  Beside the fields, `ifRevisionID` and `ifMatch` always guard the write, so a
  document with a field of that name would be refused by its own value, and the
  guard sync sends would take the field's place. Under `content` a field is a
  field. Older servers read this body the same way, and store no guard from it.
  """

  alias Barkpark.Content.Envelope

  @columns ~w(doc_id type title status rev dataset content)

  @doc """
  `doc` is an event's document: rendered, with its fields beside `_id`, or as
  task events from the GitHub plugin hold it, with them under `content`
  already. The latter is returned as it is.
  """
  @spec nest(map()) :: map()
  def nest(doc) do
    if nested?(doc) do
      doc
    else
      {keys, fields} = Map.split(doc, ~w(_id _type title))
      Map.put(keys, "content", Map.drop(fields, Envelope.reserved_keys()))
    end
  end

  # `Tasks.Internal.envelope_document/1` always has `doc_id` and never `_rev`.
  # A rendered document always has `_rev`, and its `content` is a field.
  defp nested?(%{"doc_id" => id, "content" => %{}} = doc)
       when is_binary(id) and not is_map_key(doc, "_rev"),
       do: Map.drop(doc, Envelope.reserved_keys() ++ @columns) == %{}

  defp nested?(_doc), do: false
end
