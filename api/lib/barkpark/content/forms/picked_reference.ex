defmodule Barkpark.Content.Forms.PickedReference do
  @moduledoc """
  A stored reference pointed at another document (task-084d5e8471b6e403).

  What belongs to the place in the document stays: a row's `_key`, `_type`,
  a key of the reference's own. What was said about the old target goes:

    * `_strengthenOnPublish` waited for the old document to be published;
    * `_weak` is as the schema says. On a field declared weak the new reference
      is weak, or the document it names could not be deleted. On any other it is
      strong: a weak one left there would let the new document be deleted while
      this one uses it.

  The same document again changes nothing.
  """

  alias Barkpark.Content.CanonicalShapes

  @doc "`stored` (an object) pointing at `id`, in the reference field `field`."
  @spec put(map(), map(), String.t()) :: map()
  def put(_field, %{"_ref" => id} = stored, id), do: stored

  def put(field, %{} = stored, id) when is_binary(id) do
    kept = stored |> Map.drop(["_strengthenOnPublish", "_weak"]) |> Map.merge(weak(field))
    now = Map.put(kept, "_ref", id)

    if is_map_key(field, CanonicalShapes.keep_key()),
      do: now,
      else: Map.put_new(now, "_type", "reference")
  end

  @doc "A new reference to `id` in the reference field `field`, as an object."
  @spec new(map(), String.t()) :: map()
  def new(field, id), do: Map.merge(%{"_ref" => id, "_type" => "reference"}, weak(field))

  defp weak(%{"weak" => true}), do: %{"_weak" => true}
  defp weak(_field), do: %{}
end
