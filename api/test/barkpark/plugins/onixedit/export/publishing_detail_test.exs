defmodule Barkpark.Plugins.OnixEdit.Export.PublishingDetailTest do
  use ExUnit.Case, async: true

  alias Barkpark.Plugins.OnixEdit.{Export, Importer}
  alias Barkpark.Plugins.OnixEdit.Export.PublishingDetail

  @sent_at ~U[2026-04-29 12:00:00Z]

  defp publishing_detail do
    %{
      "imprint" => %{"imprintName" => "Demo Forlag"},
      "publishers" => [%{"publishingRole" => "01", "publisherName" => "Acme Pub"}],
      "cityOfPublication" => "Oslo",
      "countryOfPublication" => "NO",
      "publishingStatus" => "07",
      "publishingStatusNote" => "Utsolgt fra forlaget.",
      "publishingDates" => [%{"publishingDateRole" => "01", "date" => "2026-04-29"}],
      "latestReprintNumber" => "3",
      "copyrightStatement" => %{
        "copyrightYear" => "2026",
        "copyrightOwners" => [%{"corporateName" => "Acme Pub"}]
      }
    }
  end

  defp book do
    %{
      "_publishedId" => "pd1",
      "productIdentifiers" => [%{"productIdType" => "15", "idValue" => "9788234567890"}],
      "productForm" => "BB",
      "titleDetails" => [
        %{
          "titleType" => "01",
          "titleElements" => [%{"titleElementLevel" => "01", "titleText" => "Utsolgt bok"}]
        }
      ],
      "contributors" => [
        %{"contributorRole" => "A01", "personName" => %{"keyNames" => "Hamsun"}}
      ],
      "publishingDetail" => publishing_detail()
    }
  end

  defp render(pd) do
    %{"publishingDetail" => pd}
    |> PublishingDetail.build()
    |> XmlBuilder.generate()
    |> IO.iodata_to_binary()
  end

  test "an out-of-print book writes PublishingStatus 07 and the new children in XSD order" do
    bin = render(publishing_detail())

    assert bin =~ "<PublishingStatus>07</PublishingStatus>"

    order =
      ~w(Imprint Publisher CityOfPublication CountryOfPublication PublishingStatus
         PublishingStatusNote PublishingDate LatestReprintNumber CopyrightStatement)
      |> Enum.map(fn tag ->
        {pos, _} = :binary.match(bin, "<#{tag}>")
        pos
      end)

    assert order == Enum.sort(order)

    assert bin =~ "<CityOfPublication>Oslo</CityOfPublication>"
    assert bin =~ "<CountryOfPublication>NO</CountryOfPublication>"
    assert bin =~ "<LatestReprintNumber>3</LatestReprintNumber>"

    assert bin =~
             ~r|<CopyrightStatement>\s*<CopyrightYear>2026</CopyrightYear>\s*<CopyrightOwner>\s*<CorporateName>Acme Pub</CorporateName>|
  end

  test "a status note without a status is not written" do
    bin =
      publishing_detail()
      |> Map.delete("publishingStatus")
      |> render()

    refute bin =~ "PublishingStatus"
  end

  test "a copyright statement with no year and no owners is not written" do
    bin =
      publishing_detail()
      |> Map.put("copyrightStatement", %{"copyrightYear" => " ", "copyrightOwners" => [%{}]})
      |> render()

    refute bin =~ "Copyright"
  end

  test "an import round trip reads the new fields back" do
    {:ok, xml1} = Export.to_string(book(), sent_at: @sent_at)
    {:ok, [product]} = Importer.parse(xml1)

    pd = product["publishingDetail"]
    assert pd["publishingStatus"] == "07"
    assert pd["publishingStatusNote"] == "Utsolgt fra forlaget."
    assert pd["cityOfPublication"] == "Oslo"
    assert pd["countryOfPublication"] == "NO"
    assert pd["latestReprintNumber"] == "3"

    assert pd["copyrightStatement"] == %{
             "copyrightYear" => "2026",
             "copyrightOwners" => [%{"corporateName" => "Acme Pub"}]
           }

    {:ok, xml2} = Export.to_string(product, sent_at: @sent_at)
    assert publishing_block(xml1) == publishing_block(xml2)
  end

  defp publishing_block(xml) do
    [block] = Regex.run(~r|<PublishingDetail>.*</PublishingDetail>|s, xml)
    block
  end

  describe "XSD gate (skipped when xmllint is missing)" do
    setup do
      if System.find_executable("xmllint"),
        do: :ok,
        else: {:skip, "xmllint not on PATH — install libxml2-utils to run the XSD gate"}
    end

    test "the out-of-print book passes the ONIX 3.0 XSD" do
      assert {:ok, _iodata} = Export.to_iodata(book())
    end
  end
end
