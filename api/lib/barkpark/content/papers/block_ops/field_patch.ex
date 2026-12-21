defmodule Barkpark.Content.Papers.BlockOps.FieldPatch do
  @moduledoc """
  Applies a rich text field batch to its source blocks before validation and persistence.
  """

  alias Barkpark.Content.Writer
  alias Barkpark.PortableDoc.{Patch, Projection}

  @doc """
  Returns the original and edited field blocks and the updated document block list.
  The list is nil when the document does not project fields from top-level blocks.
  """
  def apply(content, schema, field, ops) do
    patch_field_blocks(field, content[field], projecting_blocks(content, schema), ops)
  end

  defp projecting_blocks(%{"blocks" => blocks}, schema) when is_list(blocks) do
    unless Writer.declares_ordinary_blocks_array?(schema), do: blocks
  end

  defp projecting_blocks(_, _), do: nil

  # A field operation must have the same effect in the free region and in the
  # full list. Applying it by id preserves interleaved bindings and catches id
  # collisions with them. Never let a body batch add, drop or edit a binding.
  defp patch_field_blocks("body", _body, top, ops) when is_list(top) do
    {bound, free} = Projection.partition(top)

    with {:ok, edited} <- Patch.apply_patches(free, ops),
         {:ok, updated} <-
           if(bound == [], do: {:ok, edited}, else: Patch.apply_patches(top, ops)),
         {^bound, ^edited} <- Projection.partition(updated) do
      {:ok, free, edited, updated}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_field_binding}
    end
  end

  # Neither the source array nor its derived preview is an independent field.
  defp patch_field_blocks(field, _body, top, _ops)
       when is_list(top) and field in ["blocks", "preview"],
       do: {:error, :not_editable_projection}

  defp patch_field_blocks(_field, body, top, ops) do
    blocks = field_blocks(body)
    with {:ok, edited} <- Patch.apply_patches(blocks, ops), do: {:ok, blocks, edited, top}
  end

  @doc "Reads projected, bare list and legacy plain text values for both patching and revision checks."
  @spec field_blocks(term()) :: [map()]
  def field_blocks(%{"blocks" => blocks}) when is_list(blocks), do: blocks
  def field_blocks(blocks) when is_list(blocks), do: blocks

  def field_blocks(text) when is_binary(text) do
    case String.trim(text) do
      "" ->
        []

      t ->
        [
          %{
            "id" => "b-" <> Base.encode16(:crypto.strong_rand_bytes(6), case: :lower),
            "type" => "paragraph",
            "content" => [%{"type" => "text", "value" => t}]
          }
        ]
    end
  end

  def field_blocks(_), do: []
end
