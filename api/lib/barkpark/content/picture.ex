defmodule Barkpark.Content.Picture do
  @moduledoc """
  Which picture a stored image shows, if any (task-55c5fa3274ae1182).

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

  # What stands on an image beside its picture. A key this does not know may be a
  # picture, written past the Studio, so it counts as one.
  @beside ~w(_key _type alt hotspot crop focalX focalY width height lqip)
  @names ~w(asset url assetId id)

  @doc """
  Whether `image` shows no picture: none stored, a row whose image was taken away
  (`_key`, `_type`), or only words written before one is chosen (`alt`, and the
  subfields the schema declares in `fields`).
  """
  @spec blank?(term(), term()) :: boolean()
  def blank?(%{} = image, fields) do
    declared = for %{} = field <- List.wrap(fields), do: Map.get(field, :name) || field["name"]

    image
    |> Map.drop(@beside ++ (declared -- @names))
    |> Enum.all?(fn
      {"asset", %{} = asset} -> asset |> Map.delete("_type") |> Map.values() |> unset?()
      {_key, value} -> unset?([value])
    end)
  end

  def blank?(value, _fields), do: unset?([value])

  defp unset?(values), do: Enum.all?(values, &(&1 in [nil, ""]))

  defp id(id),
    do: {:id, id |> String.replace_prefix("drafts.", "") |> String.replace_prefix("asset-", "")}
end
