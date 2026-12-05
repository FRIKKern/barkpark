defmodule Barkpark.Plugins.OnixEdit.Export.RelatedMaterialTest do
  use ExUnit.Case, async: true

  alias Barkpark.Plugins.OnixEdit.{Export, Importer}
  alias Barkpark.Plugins.OnixEdit.Export.RelatedMaterial

  @sent_at ~U[2026-04-29 12:00:00Z]
  @print_isbn "9788234567896"

  defp related_material do
    %{
      "relatedProducts" => [
        %{
          "productRelationCode" => "13",
          "productIdentifier" => %{"productIDType" => "15", "idValue" => @print_isbn},
          "productForm" => "BB"
        }
      ]
    }
  end

  defp ebook(extra \\ %{}) do
    Map.merge(
      %{
        "_publishedId" => "rm1",
        "productIdentifiers" => [%{"productIdType" => "15", "idValue" => "9788234567889"}],
        "productForm" => "ED",
        "titleDetails" => [
          %{
            "titleType" => "01",
            "titleElements" => [%{"titleElementLevel" => "01", "titleText" => "Ebok"}]
          }
        ],
        "contributors" => [
          %{"contributorRole" => "A01", "personName" => %{"keyNames" => "Hamsun"}}
        ],
        "publishingDetail" => %{"publishers" => [%{"publisherName" => "Acme Pub"}]}
      },
      extra
    )
  end

  defp render_xml(book) do
    book |> Export.to_xml(sent_at: @sent_at) |> IO.iodata_to_binary()
  end

  test "an ebook names its print edition in RelatedProduct, before ProductSupply" do
    bin = render_xml(ebook(%{"relatedMaterial" => related_material()}))

    assert bin =~
             ~r|<RelatedMaterial>\s*<RelatedProduct>\s*<ProductRelationCode>13</ProductRelationCode>\s*<ProductIdentifier>\s*<ProductIDType>15</ProductIDType>\s*<IDValue>#{@print_isbn}</IDValue>\s*</ProductIdentifier>\s*<ProductForm>BB</ProductForm>\s*</RelatedProduct>\s*</RelatedMaterial>|

    {rm, _} = :binary.match(bin, "<RelatedMaterial>")
    {pd, _} = :binary.match(bin, "<PublishingDetail>")
    {ps, _} = :binary.match(bin, "<ProductSupply>")
    assert pd < rm and rm < ps
  end

  test "no relatedMaterial writes no element" do
    refute render_xml(ebook()) =~ "RelatedMaterial"
    assert RelatedMaterial.build(%{"relatedMaterial" => %{"relatedProducts" => []}}) == nil
  end

  test "an entry without a code or an identifier is skipped" do
    rm = %{
      "relatedProducts" => [
        %{"productIdentifier" => %{"productIDType" => "15", "idValue" => @print_isbn}},
        %{"productRelationCode" => "06", "productIdentifier" => %{"productIDType" => "15"}}
      ],
      "relatedWorks" => [%{"workRelationCode" => "01"}]
    }

    assert RelatedMaterial.build(%{"relatedMaterial" => rm}) == nil
  end

  test "RelatedWork comes before RelatedProduct" do
    rm =
      Map.put(related_material(), "relatedWorks", [
        %{
          "workRelationCode" => "01",
          "workIdentifier" => %{"workIDType" => "01", "idValue" => "W-1"}
        }
      ])

    bin =
      %{"relatedMaterial" => rm}
      |> RelatedMaterial.build()
      |> XmlBuilder.generate()
      |> IO.iodata_to_binary()

    assert bin =~
             ~r|<RelatedWork>\s*<WorkRelationCode>01</WorkRelationCode>\s*<WorkIdentifier>\s*<WorkIDType>01</WorkIDType>\s*<IDValue>W-1</IDValue>|

    {work, _} = :binary.match(bin, "<RelatedWork>")
    {product, _} = :binary.match(bin, "<RelatedProduct>")
    assert work < product
  end

  test "an import reads the related product back" do
    xml = render_xml(ebook(%{"relatedMaterial" => related_material()}))
    {:ok, [product]} = Importer.parse(xml)

    assert product["relatedMaterial"] == related_material()
  end

  describe "XSD gate (skipped when xmllint is missing)" do
    setup do
      if System.find_executable("xmllint"),
        do: :ok,
        else: {:skip, "xmllint not on PATH — install libxml2-utils to run the XSD gate"}
    end

    test "the ebook with a related print edition passes the ONIX 3.0 XSD" do
      assert {:ok, _iodata} = Export.to_iodata(ebook(%{"relatedMaterial" => related_material()}))
    end
  end
end
