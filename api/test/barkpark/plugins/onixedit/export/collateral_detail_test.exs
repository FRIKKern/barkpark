defmodule Barkpark.Plugins.OnixEdit.Export.CollateralDetailTest do
  @moduledoc """
  `<CollateralDetail>` writes a book's prizes as `<Prize>`, after every
  `<SupportingResource>`, and its cited content (reviews, bestseller lists)
  as `<CitedContent>`, between `<TextContent>` and `<SupportingResource>`;
  a resource version carries its features and date. The importer reads all
  of it back.

  Pure unit tests; the XSD gate needs `xmllint` (CI installs libxml2-utils).
  """

  use ExUnit.Case, async: true

  alias Barkpark.Plugins.OnixEdit.Export
  alias Barkpark.Plugins.OnixEdit.Export.CollateralDetail
  alias Barkpark.Plugins.OnixEdit.Importer

  @prize %{
    "prizeName" => "Brageprisen",
    "prizeYear" => "2025",
    "prizeCountry" => "NO",
    "prizeCode" => "01",
    "prizeStatement" => "Vinner av Brageprisen for skjønnlitteratur.",
    "prizeJury" => "Juryen for Brageprisen"
  }

  defp book(collateral) do
    %{
      "_publishedId" => "pz",
      "productIdentifiers" => [%{"productIdType" => "15", "idValue" => "9788234567890"}],
      "productForm" => "BB",
      "titleDetails" => [
        %{
          "titleType" => "01",
          "titleElements" => [%{"titleElementLevel" => "01", "titleText" => "Min nye bok"}]
        }
      ],
      "contributors" => [
        %{"contributorRole" => "A01", "personName" => %{"keyNames" => "Hamsun"}}
      ],
      "collateralDetail" => collateral,
      "publishingDetail" => %{
        "publishers" => [%{"publishingRole" => "01", "publisherName" => "Acme Pub"}],
        "publishingDates" => [%{"publishingDateRole" => "01", "date" => "2026-04-29"}]
      }
    }
  end

  defp with_resource_and_prize do
    %{
      "textContents" => [
        %{"textType" => "03", "contentAudience" => "00", "text" => %{"nob" => "Beskrivelse."}}
      ],
      "supportingResources" => [
        %{
          "resourceContentType" => "01",
          "contentAudience" => "00",
          "resourceMode" => "03",
          "resourceVersions" => [
            %{"resourceForm" => "02", "resourceLink" => "https://api.barkpark.cloud/c.jpg"}
          ]
        }
      ],
      "prizes" => [@prize]
    }
  end

  defp xml(book_doc), do: book_doc |> Export.to_xml() |> IO.iodata_to_binary()

  describe "Prize" do
    test "a prize-winning book writes Prize after SupportingResource, children in XSD order" do
      out = xml(book(with_resource_and_prize()))

      assert out =~
               ~r|</SupportingResource>\s*<Prize>\s*<PrizeName>Brageprisen</PrizeName>\s*<PrizeYear>2025</PrizeYear>\s*<PrizeCountry>NO</PrizeCountry>\s*<PrizeCode>01</PrizeCode>\s*<PrizeStatement>Vinner av Brageprisen for skjønnlitteratur.</PrizeStatement>\s*<PrizeJury>Juryen for Brageprisen</PrizeJury>\s*</Prize>\s*</CollateralDetail>|u
    end

    test "a book whose only collateral is a prize still gets CollateralDetail" do
      assert CollateralDetail.build(book(%{"prizes" => [%{"prizeName" => "Brageprisen"}]})) != nil

      out = xml(book(%{"prizes" => [%{"prizeName" => "Brageprisen"}]}))

      assert out =~
               ~r|<CollateralDetail>\s*<Prize>\s*<PrizeName>Brageprisen</PrizeName>\s*</Prize>|
    end

    test "a prize with no name is dropped, and with nothing else so is CollateralDetail" do
      assert CollateralDetail.build(book(%{"prizes" => [%{"prizeYear" => "2025"}]})) == nil
      refute xml(book(%{"prizes" => [%{"prizeName" => "  "}]})) =~ "<Prize>"
    end

    test "the importer reads the prize back" do
      {:ok, [imported | _]} = Importer.parse(xml(book(with_resource_and_prize())))
      assert get_in(imported, ["collateralDetail", "prizes"]) == [@prize]
    end
  end

  @reviewed %{
    "textType" => "06",
    "contentAudience" => "00",
    "text" => %{"nob" => "En sterk debut."},
    "textAuthor" => "Litteraturredaksjonen",
    "textSourceCorporate" => "Aftenposten",
    "textSourceTitle" => "Bokanmeldelser"
  }

  describe "TextContent source title" do
    test "a review's source title is written as the ONIX 3.0 SourceTitle, after TextSourceCorporate" do
      out = xml(book(%{"textContents" => [@reviewed]}))

      assert out =~
               ~r|<TextSourceCorporate>Aftenposten</TextSourceCorporate>\s*<SourceTitle>Bokanmeldelser</SourceTitle>\s*</TextContent>|

      refute out =~ "TextSourceTitle"
    end

    test "the importer reads the source title back unchanged" do
      {:ok, [imported | _]} = Importer.parse(xml(book(%{"textContents" => [@reviewed]})))
      assert get_in(imported, ["collateralDetail", "textContents"]) == [@reviewed]
    end
  end

  @cited %{
    "citedContentType" => "01",
    "contentAudience" => "00",
    "sourceType" => "01",
    "sourceTitle" => "Aftenposten",
    "resourceLink" => "https://example.com/anmeldelse",
    "citedDate" => %{"contentDateRole" => "01", "date" => "2026-03-01"}
  }

  describe "CitedContent" do
    test "a cited review is written after TextContent and before SupportingResource, children in XSD order" do
      out = xml(book(Map.put(with_resource_and_prize(), "citedContents", [@cited])))

      assert out =~
               ~r|</TextContent>\s*<CitedContent>\s*<CitedContentType>01</CitedContentType>\s*<ContentAudience>00</ContentAudience>\s*<SourceType>01</SourceType>\s*<SourceTitle>Aftenposten</SourceTitle>\s*<ResourceLink>https://example.com/anmeldelse</ResourceLink>\s*<ContentDate>\s*<ContentDateRole>01</ContentDateRole>\s*<Date>20260301</Date>\s*</ContentDate>\s*</CitedContent>\s*<SupportingResource>|
    end

    test "ContentAudience defaults to 00" do
      out = xml(book(%{"citedContents" => [Map.delete(@cited, "contentAudience")]}))

      assert out =~
               ~r|<CitedContentType>01</CitedContentType>\s*<ContentAudience>00</ContentAudience>|
    end

    test "an entry with no type is dropped, and with nothing else so is CollateralDetail" do
      no_type = Map.delete(@cited, "citedContentType")
      assert CollateralDetail.build(book(%{"citedContents" => [no_type]})) == nil

      refute xml(book(%{"citedContents" => [%{@cited | "citedContentType" => " "}]})) =~
               "<CitedContent>"
    end

    test "an entry with no source title is dropped" do
      no_title = Map.delete(@cited, "sourceTitle")
      assert CollateralDetail.build(book(%{"citedContents" => [no_title]})) == nil
    end

    test "the importer reads the cited content back" do
      {:ok, [imported | _]} = Importer.parse(xml(book(%{"citedContents" => [@cited]})))
      assert get_in(imported, ["collateralDetail", "citedContents"]) == [@cited]
    end
  end

  @cover_version %{
    "resourceForm" => "02",
    "resourceVersionFeatures" => [
      %{"resourceVersionFeatureType" => "02", "featureValue" => "1600"},
      %{"resourceVersionFeatureType" => "03", "featureValue" => "2400"}
    ],
    "resourceLink" => "https://api.barkpark.cloud/c.jpg",
    "contentDate" => %{"contentDateRole" => "17", "date" => "2026-02-14"}
  }

  defp versions_path, do: ["supportingResources", Access.at(0), "resourceVersions"]

  defp with_cover_version, do: with_version(@cover_version)

  defp with_version(version), do: put_in(with_resource_and_prize(), versions_path(), [version])

  describe "ResourceVersion features and date" do
    test "a cover's pixel size and last-updated date are written in XSD order" do
      out = xml(book(with_cover_version()))

      assert out =~
               ~r|<ResourceVersion>\s*<ResourceForm>02</ResourceForm>\s*<ResourceVersionFeature>\s*<ResourceVersionFeatureType>02</ResourceVersionFeatureType>\s*<FeatureValue>1600</FeatureValue>\s*</ResourceVersionFeature>\s*<ResourceVersionFeature>\s*<ResourceVersionFeatureType>03</ResourceVersionFeatureType>\s*<FeatureValue>2400</FeatureValue>\s*</ResourceVersionFeature>\s*<ResourceLink>https://api.barkpark.cloud/c.jpg</ResourceLink>\s*<ContentDate>\s*<ContentDateRole>17</ContentDateRole>\s*<Date>20260214</Date>\s*</ContentDate>\s*</ResourceVersion>|
    end

    test "a feature with no type is dropped" do
      version = %{@cover_version | "resourceVersionFeatures" => [%{"featureValue" => "1600"}]}
      out = xml(book(with_version(version)))
      refute out =~ "<ResourceVersionFeature>"
      assert out =~ "<ResourceLink>https://api.barkpark.cloud/c.jpg</ResourceLink>"
    end

    test "the importer reads the features and the date back" do
      {:ok, [imported | _]} = Importer.parse(xml(book(with_cover_version())))

      assert get_in(imported, ["collateralDetail" | versions_path()]) == [@cover_version]
    end
  end

  describe "Prize — real XSD gate" do
    setup do
      if System.find_executable("xmllint") do
        :ok
      else
        {:skip, "xmllint not on PATH — install libxml2-utils to run the XSD gate"}
      end
    end

    @tag :validator
    test "a book with one prize after its SupportingResource passes the XSD" do
      assert {:ok, _iodata} = Export.to_iodata(book(with_resource_and_prize()))
    end

    @tag :validator
    test "a book whose only collateral is a prize passes the XSD" do
      assert {:ok, _iodata} = Export.to_iodata(book(%{"prizes" => [@prize]}))
    end

    @tag :validator
    test "a review with a source title passes the XSD" do
      assert {:ok, _iodata} = Export.to_iodata(book(%{"textContents" => [@reviewed]}))
    end

    @tag :validator
    test "a book with a cited review between TextContent and SupportingResource passes the XSD" do
      collateral = Map.put(with_resource_and_prize(), "citedContents", [@cited])
      assert {:ok, _iodata} = Export.to_iodata(book(collateral))
    end

    @tag :validator
    test "a cover with pixel-size features and a last-updated date passes the XSD" do
      assert {:ok, _iodata} = Export.to_iodata(book(with_cover_version()))
    end
  end
end
