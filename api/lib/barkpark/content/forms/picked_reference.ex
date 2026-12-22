defmodule Barkpark.Content.Forms.PickedReference do
  @moduledoc """
  A stored reference pointed at another document (task-4a756d15b1672d5a).

  What belongs to the place in the document stays: a row's `_key`, `_type`,
  a key of the reference's own. What was said about the old target goes:

    * `_strengthenOnPublish` waited for the old document to be published;
    * `_weak` stays only on a field the schema declares weak. On any other
      field a new pick is a strong reference: a weak one left there would let
      the new document be deleted while this one uses it.

  The same document again changes nothing.
  """

  @doc "`stored` (an object) pointing at `id`, in the reference field `field`."
  @spec put(map(), map(), String.t()) :: map()
  def put(_field, %{"_ref" => id} = stored, id), do: stored

  def put(field, %{} = stored, id) when is_binary(id) do
    kept = Map.delete(stored, "_strengthenOnPublish")
    kept = if field["weak"] == true, do: kept, else: Map.delete(kept, "_weak")
    Map.put(kept, "_ref", id)
  end
end
