defmodule Barkpark.Content.Picture do
  @moduledoc """
  Which picture a stored image shows (task-55c5fa3274ae1182).

  An image is one whole: its crop, focal point, caption and alt text were
  written about the picture it names. Where two editors' changes of an image are
  brought together, its parts mix only on the same picture (`ValueUndo`,
  `Forms.ObjectRebase`): one editor's crop never lands on another's new image.
  """

  @doc """
  What names the picture of `image`: the id of its asset, in either stored shape
  and with no `drafts.` or `asset-` before it, else its address. Nil when it
  names none: an empty row, or words written before a picture is chosen.
  """
  @spec of(term()) :: term()
  def of(%{"asset" => %{"_ref" => ref}}) when is_binary(ref) and ref != "", do: id(ref)
  def of(%{"assetId" => id}) when is_binary(id) and id != "", do: id(id)
  def of(%{"id" => id}) when is_binary(id) and id != "", do: id(id)
  def of(%{"url" => url}) when is_binary(url) and url != "", do: {:url, url}
  def of(_image), do: nil

  defp id(id),
    do: {:id, id |> String.replace_prefix("drafts.", "") |> String.replace_prefix("asset-", "")}
end
