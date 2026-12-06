defmodule Barkpark.Plugins.OnixEdit.ImportRoundtripTest do
  use ExUnit.Case, async: true

  alias Barkpark.Plugins.OnixEdit.{Export, Importer}

  @fixture_path Path.expand("../../../fixtures/onix/full-book.json", __DIR__)
  @proof_path Path.expand("../../../fixtures/onix/onix-sample.xml", __DIR__)
  @pinned_sent_at ~U[2026-04-29 12:00:00Z]

  test "XML → JSON → XML is byte-stable for the proof artifact" do
    xml1 = File.read!(@proof_path)

    {:ok, [product]} = Importer.parse(xml1)
    {:ok, xml2} = Export.to_string(product, sent_at: @pinned_sent_at)

    if xml1 != xml2 do
      diff_hint = first_diff_hint(xml1, xml2)

      flunk("""
      ONIX round-trip drift detected.

      The proof artifact was exported with sent_at = #{inspect(@pinned_sent_at)},
      so byte-stable round-trip is expected.

      First divergence (≈64 bytes):
      #{diff_hint}
      """)
    end

    assert xml1 == xml2
  end

  test "exporting full-book.json then importing then re-exporting is byte-stable" do
    book = @fixture_path |> File.read!() |> Jason.decode!()

    {:ok, xml1} = Export.to_string(book, sent_at: @pinned_sent_at)
    {:ok, [product]} = Importer.parse(xml1)
    {:ok, xml2} = Export.to_string(product, sent_at: @pinned_sent_at)

    if xml1 != xml2 do
      diff_hint = first_diff_hint(xml1, xml2)
      flunk("Round-trip drift on full-book.json fixture.\n\nFirst divergence:\n#{diff_hint}")
    end

    assert xml1 == xml2
  end

  test "languages and extents survive export, import and re-export" do
    languages = [%{"languageRole" => "01", "languageCode" => "nob", "countryCode" => "NO"}]

    extents = [
      %{"extentType" => "00", "extentValue" => "320", "extentUnit" => "03"},
      %{"extentType" => "03", "extentValueRoman" => "xii", "extentUnit" => "03"}
    ]

    book =
      @fixture_path
      |> File.read!()
      |> Jason.decode!()
      |> Map.merge(%{"languages" => languages, "extents" => extents})

    {:ok, xml1} = Export.to_string(book, sent_at: @pinned_sent_at)
    {:ok, [product]} = Importer.parse(xml1)

    assert product["languages"] == languages
    assert product["extents"] == extents

    {:ok, xml2} = Export.to_string(product, sent_at: @pinned_sent_at)
    assert xml1 == xml2, "round-trip drift:\n#{first_diff_hint(xml1, xml2)}"
  end

  test "product form features survive export, import and re-export" do
    features = [
      %{"productFormFeatureType" => "09", "productFormFeatureValue" => "52"},
      %{
        "productFormFeatureType" => "15",
        "productFormFeatureValue" => "101A",
        "productFormFeatureDescription" => "EPUB 3"
      }
    ]

    book =
      @fixture_path
      |> File.read!()
      |> Jason.decode!()
      |> Map.put("productFormFeatures", features)

    {:ok, xml1} = Export.to_string(book, sent_at: @pinned_sent_at)
    {:ok, [product]} = Importer.parse(xml1)

    assert product["productFormFeatures"] == features

    {:ok, xml2} = Export.to_string(product, sent_at: @pinned_sent_at)
    assert xml1 == xml2, "round-trip drift:\n#{first_diff_hint(xml1, xml2)}"
  end

  test "e-book technical protection and usage constraints survive export, import and re-export" do
    constraints = [
      %{
        "epubUsageType" => "02",
        "epubUsageStatus" => "02",
        "epubUsageLimit" => %{"quantity" => "10", "epubUsageUnit" => "05"}
      },
      %{"epubUsageType" => "06", "epubUsageStatus" => "03"}
    ]

    book =
      @fixture_path
      |> File.read!()
      |> Jason.decode!()
      |> Map.merge(%{
        "epubTechnicalProtection" => "02",
        "epubUsageConstraints" => constraints
      })

    {:ok, xml1} = Export.to_string(book, sent_at: @pinned_sent_at)
    {:ok, [product]} = Importer.parse(xml1)

    assert product["epubTechnicalProtection"] == "02"
    assert product["epubUsageConstraints"] == constraints

    {:ok, xml2} = Export.to_string(product, sent_at: @pinned_sent_at)
    assert xml1 == xml2, "round-trip drift:\n#{first_diff_hint(xml1, xml2)}"
  end

  test "cited content survives export, import and re-export" do
    cited = [
      %{
        "citedContentType" => "01",
        "contentAudience" => "00",
        "sourceType" => "01",
        "sourceTitle" => "Aftenposten",
        "resourceLink" => "https://example.com/anmeldelse",
        "citedDate" => %{"contentDateRole" => "01", "date" => "2026-03-01"}
      },
      %{
        "citedContentType" => "02",
        "contentAudience" => "00",
        "sourceTitle" => "Bestselgerlisten"
      }
    ]

    book =
      @fixture_path
      |> File.read!()
      |> Jason.decode!()
      |> put_in(["collateralDetail", "citedContents"], cited)

    {:ok, xml1} = Export.to_string(book, sent_at: @pinned_sent_at)
    {:ok, [product]} = Importer.parse(xml1)

    assert get_in(product, ["collateralDetail", "citedContents"]) == cited

    {:ok, xml2} = Export.to_string(product, sent_at: @pinned_sent_at)
    assert xml1 == xml2, "round-trip drift:\n#{first_diff_hint(xml1, xml2)}"
  end

  test "a cover's pixel size and last-updated date survive export, import and re-export" do
    versions = [
      %{
        "resourceForm" => "02",
        "resourceVersionFeatures" => [
          %{"resourceVersionFeatureType" => "02", "featureValue" => "1600"},
          %{"resourceVersionFeatureType" => "03", "featureValue" => "2400"},
          %{"resourceVersionFeatureType" => "05", "featureValue" => "1.2"}
        ],
        "resourceLink" => "https://api.barkpark.cloud/media/p9-cover.jpg",
        "contentDate" => %{"contentDateRole" => "17", "date" => "2026-02-14"}
      }
    ]

    path = ["collateralDetail", "supportingResources", Access.at(0), "resourceVersions"]

    book =
      @fixture_path
      |> File.read!()
      |> Jason.decode!()
      |> put_in(path, versions)

    {:ok, xml1} = Export.to_string(book, sent_at: @pinned_sent_at)
    {:ok, [product]} = Importer.parse(xml1)

    assert get_in(product, path) == versions

    {:ok, xml2} = Export.to_string(product, sent_at: @pinned_sent_at)
    assert xml1 == xml2, "round-trip drift:\n#{first_diff_hint(xml1, xml2)}"
  end

  test "a contributor's name type and ISNI survive export, import and re-export" do
    ids = [
      %{"nameIdType" => "16", "idValue" => "0000000121032683"},
      %{"nameIdType" => "01", "idTypeName" => "Publisher ID", "idValue" => "AUTH-7"}
    ]

    book = @fixture_path |> File.read!() |> Jason.decode!()
    [first | rest] = book["contributors"]
    first = Map.merge(first, %{"nameType" => "00", "nameIdentifiers" => ids})
    book = Map.put(book, "contributors", [first | rest])

    {:ok, xml1} = Export.to_string(book, sent_at: @pinned_sent_at)
    {:ok, [product]} = Importer.parse(xml1)

    [imported | _] = product["contributors"]
    assert imported["nameType"] == "00"
    assert imported["nameIdentifiers"] == ids

    {:ok, xml2} = Export.to_string(product, sent_at: @pinned_sent_at)
    assert xml1 == xml2, "round-trip drift:\n#{first_diff_hint(xml1, xml2)}"
  end

  test "market status, market dates and supply dates survive import and re-export" do
    xml1 =
      @proof_path
      |> File.read!()
      |> String.replace(
        "      </Market>\n",
        """
              </Market>
              <MarketPublishingDetail>
                <MarketPublishingStatus>08</MarketPublishingStatus>
                <MarketDate>
                  <MarketDateRole>01</MarketDateRole>
                  <Date>20260601</Date>
                </MarketDate>
              </MarketPublishingDetail>
        """,
        global: false
      )
      |> String.replace(
        "        <ProductAvailability>20</ProductAvailability>\n",
        """
                <ProductAvailability>20</ProductAvailability>
                <SupplyDate>
                  <SupplyDateRole>08</SupplyDateRole>
                  <Date dateformat="01">202607</Date>
                </SupplyDate>
        """,
        global: false
      )

    assert xml1 =~ "<MarketPublishingStatus>08</MarketPublishingStatus>"
    assert xml1 =~ "<SupplyDateRole>08</SupplyDateRole>"

    {:ok, [product]} = Importer.parse(xml1)
    [supply | _] = product["productSupplies"]

    assert %{
             "marketPublishingStatus" => "08",
             "marketDates" => [%{"marketDateRole" => "01", "date" => "2026-06-01"}]
           } = supply["marketPublishingDetail"]

    assert [%{"supplyDates" => [%{"supplyDateRole" => "08", "date" => "202607"}]}] =
             supply["supplyDetails"]

    # Export.to_string validates against the ONIX 3.0 XSD before it returns :ok.
    {:ok, xml2} = Export.to_string(product, sent_at: @pinned_sent_at)

    assert xml2 =~ ~s|<Date dateformat="01">202607</Date>|
    assert xml1 == xml2, "round-trip drift:\n#{first_diff_hint(xml1, xml2)}"
  end

  test "a TextContent sent in English then Norwegian keeps both and exports the Norwegian" do
    nob = "En medrivende roman om kjærlighet og lengsel."
    eng = "A captivating novel about love and longing."

    xml1 =
      @proof_path
      |> File.read!()
      |> String.replace(
        ~s|        <Text language="nob">#{nob}</Text>\n|,
        ~s|        <Text language="eng">#{eng}</Text>\n        <Text language="nob">#{nob}</Text>\n|,
        global: false
      )

    assert xml1 =~ ~s|<Text language="eng">#{eng}</Text>|

    {:ok, [product]} = Importer.parse(xml1)
    [text_content] = product["collateralDetail"]["textContents"]

    assert text_content["text"] == %{"eng" => eng, "nob" => nob}

    {:ok, xml2} = Export.to_string(product, sent_at: @pinned_sent_at)

    assert xml2 =~ ~s|<Text language="nob">#{nob}</Text>|
    refute xml2 =~ ~s|<Text language="eng">|
  end

  test "parsing the proof artifact yields one product map with expected core fields" do
    xml = File.read!(@proof_path)
    {:ok, [product]} = Importer.parse(xml)

    assert product["_publishedId"] == "p9"
    assert product["notificationType"] == "03"
    assert product["productForm"] == "BB"
    assert product["productFormDetail"] == "B102"
    assert product["themaSubjectCategory"] == ["FBA", "FBC", "Y"]

    assert [%{"idValue" => "9788234567890", "productIdType" => "15"}] =
             product["productIdentifiers"]

    assert length(product["contributors"]) == 2
    assert length(product["productSupplies"]) == 2
  end

  defp first_diff_hint(a, b) do
    max = min(byte_size(a), byte_size(b))

    idx =
      Enum.find(0..(max - 1), fn i ->
        :binary.part(a, i, 1) != :binary.part(b, i, 1)
      end) || max

    start = max(idx - 32, 0)
    len_a = min(byte_size(a) - start, 96)
    len_b = min(byte_size(b) - start, 96)

    """
    at byte #{idx}:
      xml1: ...#{inspect(binary_part(a, start, len_a))}
      xml2: ...#{inspect(binary_part(b, start, len_b))}
    """
  end
end
