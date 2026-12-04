defmodule Barkpark.Plugins.OnixEdit.Export.RelatedMaterial do
  @moduledoc """
  Builds the ONIX 3.0 `<RelatedMaterial>` block (Block 5).

  This is where an ebook names its print edition, and the other way round.
  Children, in XSD sequence order:

    * `<RelatedWork>` — one per `book.relatedMaterial.relatedWorks[]` entry:
      `<WorkRelationCode>` (List 164) then `<WorkIdentifier>` (List 16 type +
      `<IDValue>`). An entry missing its code or its identifier is skipped.
    * `<RelatedProduct>` — one per `book.relatedMaterial.relatedProducts[]`
      entry: `<ProductRelationCode>` (List 51, e.g. `06` alternative format,
      `13` epublication based on a print product), `<ProductIdentifier>`
      (List 5 type + `<IDValue>`), then `<ProductForm>` when given. An entry
      missing its code or its identifier is skipped.

  Returns `nil` when no child produces output, so the Product orchestrator
  drops the wrapper rather than emit an empty `<RelatedMaterial/>`.
  """

  @doc """
  Build a `<RelatedMaterial>` element from a book document.
  """
  @spec build(map(), keyword()) :: any() | nil
  def build(book_doc, _opts \\ []) when is_map(book_doc) do
    rm =
      case Map.get(book_doc, "relatedMaterial") do
        %{} = map -> map
        _ -> %{}
      end

    children =
      entries(rm, "relatedWorks", &build_related_work/1) ++
        entries(rm, "relatedProducts", &build_related_product/1)

    case children do
      [] -> nil
      _ -> XmlBuilder.element(:RelatedMaterial, children)
    end
  end

  defp entries(rm, key, builder) do
    rm
    |> Map.get(key)
    |> List.wrap()
    |> Enum.filter(&is_map/1)
    |> Enum.map(builder)
    |> Enum.reject(&is_nil/1)
  end

  defp build_related_work(work) do
    code = trimmed(Map.get(work, "workRelationCode"))
    id = identifier(Map.get(work, "workIdentifier"), "workIDType", :WorkIDType, :WorkIdentifier)

    if code && id do
      XmlBuilder.element(:RelatedWork, [XmlBuilder.element(:WorkRelationCode, code), id])
    end
  end

  defp build_related_product(product) do
    code = trimmed(Map.get(product, "productRelationCode"))

    id =
      identifier(
        Map.get(product, "productIdentifier"),
        "productIDType",
        :ProductIDType,
        :ProductIdentifier
      )

    if code && id do
      form = trimmed(Map.get(product, "productForm"))

      children =
        [
          XmlBuilder.element(:ProductRelationCode, code),
          id,
          if(form, do: XmlBuilder.element(:ProductForm, form))
        ]
        |> Enum.reject(&is_nil/1)

      XmlBuilder.element(:RelatedProduct, children)
    end
  end

  defp identifier(%{} = map, type_key, type_tag, wrapper_tag) do
    type = trimmed(Map.get(map, type_key))
    value = trimmed(Map.get(map, "idValue"))

    if type && value do
      XmlBuilder.element(wrapper_tag, [
        XmlBuilder.element(type_tag, type),
        XmlBuilder.element(:IDValue, value)
      ])
    end
  end

  defp identifier(_, _, _, _), do: nil

  defp trimmed(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      v -> v
    end
  end

  defp trimmed(_), do: nil
end
