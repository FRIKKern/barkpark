defmodule Barkpark.Plugins.OnixEdit.Export.DescriptiveDetailTest do
  use ExUnit.Case, async: true

  alias Barkpark.Plugins.OnixEdit.Export
  alias Barkpark.Plugins.OnixEdit.Export.{Codelists, DescriptiveDetail}

  defp xml(book_doc) do
    book_doc
    |> Export.to_xml()
    |> IO.iodata_to_binary()
  end

  defp descriptive_detail_xml(book_doc) do
    case DescriptiveDetail.build(book_doc) do
      nil -> ""
      element -> element |> XmlBuilder.generate() |> IO.iodata_to_binary()
    end
  end

  defp minimal_book do
    %{
      "_publishedId" => "p1",
      "productIdentifiers" => [
        %{"productIdType" => "03", "idValue" => "9788234567890"}
      ],
      "productForm" => "BB",
      "titleDetails" => [
        %{
          "titleType" => "01",
          "titleElements" => [
            %{"titleElementLevel" => "01", "titleText" => "Min bok"}
          ]
        }
      ],
      "contributors" => [
        %{
          "contributorRole" => "A01",
          "personName" => %{
            "personName" => "Knut Hamsun",
            "namesBeforeKey" => "Knut",
            "keyNames" => "Hamsun"
          }
        }
      ]
    }
  end

  describe "minimal book — exactly 4 DescriptiveDetail sub-blocks" do
    test "ProductComposition + ProductForm + TitleDetail + Contributor present; no ProductFormDetail or Subject" do
      bin = xml(minimal_book())

      assert bin =~ ~s|<ProductComposition>00</ProductComposition>|
      assert bin =~ ~s|<ProductForm>BB</ProductForm>|
      assert bin =~ ~s|<TitleDetail>|
      assert bin =~ ~s|<TitleText>Min bok</TitleText>|
      assert bin =~ ~s|<Contributor>|
      assert bin =~ ~s|<ContributorRole>A01</ContributorRole>|
      assert bin =~ ~s|<KeyNames>Hamsun</KeyNames>|

      refute bin =~ ~s|<ProductFormDetail>|
      refute bin =~ ~s|<MainSubject|
      refute bin =~ ~s|<Subject>|
    end

    test "ProductIdentifier sits at Product level, before DescriptiveDetail" do
      bin = xml(minimal_book())

      assert bin =~ ~s|<ProductIdentifier>|
      assert bin =~ ~s|<ProductIDType>03</ProductIDType>|
      assert bin =~ ~s|<IDValue>9788234567890</IDValue>|

      pi_index = :binary.match(bin, "<ProductIdentifier>") |> elem(0)
      dd_index = :binary.match(bin, "<DescriptiveDetail>") |> elem(0)
      assert pi_index < dd_index, "ProductIdentifier must precede DescriptiveDetail"

      nt_index = :binary.match(bin, "<NotificationType>") |> elem(0)
      assert nt_index < pi_index, "NotificationType must precede ProductIdentifier"
    end
  end

  describe "multi-Thema book — Boss Q3 main-subject convention (XSD-correct nesting)" do
    test "first Thema → <Subject> with <MainSubject/> child; remaining → plain <Subject>; ordering preserved" do
      doc =
        minimal_book()
        |> Map.put("themaSubjectCategory", ["FBA", "FBC", "Y"])

      bin = descriptive_detail_xml(doc)

      # First Subject contains the MainSubject flag AND SubjectSchemeIdentifier=93,
      # SubjectSchemeVersion, and SubjectCode for "FBA".
      assert bin =~
               ~r|<Subject>\s*<MainSubject/>\s*<SubjectSchemeIdentifier>93</SubjectSchemeIdentifier>\s*<SubjectSchemeVersion>1.6</SubjectSchemeVersion>\s*<SubjectCode>FBA</SubjectCode>\s*</Subject>|s

      # All Thema Subjects in document order: first must include <MainSubject/>,
      # subsequent must NOT.
      subjects =
        Regex.scan(~r|<Subject>(.*?)</Subject>|s, bin)
        |> Enum.map(&Enum.at(&1, 1))

      assert length(subjects) == 3
      [first | rest] = subjects

      assert first =~ ~s|<MainSubject/>|
      assert first =~ ~s|<SubjectCode>FBA</SubjectCode>|

      Enum.each(rest, fn body ->
        refute body =~ ~s|<MainSubject|,
               "non-first Subject must not contain MainSubject; got: #{body}"
      end)

      rest_codes =
        rest
        |> Enum.map(fn body ->
          [_, code] = Regex.run(~r|<SubjectCode>([^<]+)</SubjectCode>|, body)
          code
        end)

      assert rest_codes == ["FBC", "Y"]
    end

    test "single Thema → one <Subject> carrying the <MainSubject/> flag" do
      doc = Map.put(minimal_book(), "themaSubjectCategory", ["F"])
      bin = descriptive_detail_xml(doc)

      assert bin =~
               ~r|<Subject>\s*<MainSubject/>\s*<SubjectSchemeIdentifier>93</SubjectSchemeIdentifier>\s*<SubjectSchemeVersion>1.6</SubjectSchemeVersion>\s*<SubjectCode>F</SubjectCode>\s*</Subject>|s

      # Exactly one <Subject> in this case.
      assert Regex.scan(~r|<Subject>|, bin) |> length() == 1
    end
  end

  describe "full book — 7 sub-blocks populated (Product- and DescriptiveDetail-level)" do
    test "all sub-blocks present and ProductIdentifier emits once per identifier" do
      doc =
        minimal_book()
        |> Map.put("productIdentifiers", [
          %{"productIdType" => "03", "idValue" => "9788234567890"},
          %{"productIdType" => "15", "idValue" => "9788234567890"}
        ])
        |> Map.put("productFormDetail", "B102")
        |> Map.put("themaSubjectCategory", ["FBA", "FBC"])

      bin = xml(doc)

      assert bin =~ ~s|<ONIXMessage|
      assert bin =~ ~s|xmlns="http://ns.editeur.org/onix/3.0/reference"|
      assert bin =~ ~s|<RecordReference>barkpark.cloud:p1</RecordReference>|
      assert bin =~ ~s|<NotificationType>03</NotificationType>|
      assert bin =~ ~s|<ProductIDType>03</ProductIDType>|
      assert bin =~ ~s|<ProductIDType>15</ProductIDType>|
      assert bin =~ ~s|<DescriptiveDetail>|
      assert bin =~ ~s|<ProductComposition>00</ProductComposition>|
      assert bin =~ ~s|<ProductForm>BB</ProductForm>|
      assert bin =~ ~s|<ProductFormDetail>B102</ProductFormDetail>|
      assert bin =~ ~s|<TitleDetail>|
      assert bin =~ ~s|<Contributor>|
      assert bin =~ ~s|<MainSubject/>|
      assert bin =~ ~s|<SubjectCode>FBA</SubjectCode>|
      assert bin =~ ~s|<SubjectCode>FBC</SubjectCode>|

      pi_count =
        Regex.scan(~r|<ProductIdentifier>|, bin)
        |> length()

      assert pi_count == 2
    end
  end

  describe "subtitle absence" do
    test "no <Subtitle> emitted when titleElement.subtitle is missing" do
      bin = descriptive_detail_xml(minimal_book())
      refute bin =~ ~s|<Subtitle>|
    end

    test "no <Subtitle> emitted when subtitle is blank" do
      doc =
        Map.put(minimal_book(), "titleDetails", [
          %{
            "titleType" => "01",
            "titleElements" => [
              %{"titleElementLevel" => "01", "titleText" => "Min bok", "subtitle" => "  "}
            ]
          }
        ])

      bin = descriptive_detail_xml(doc)
      refute bin =~ ~s|<Subtitle>|
    end

    test "<Subtitle> emitted when present" do
      doc =
        Map.put(minimal_book(), "titleDetails", [
          %{
            "titleType" => "01",
            "titleElements" => [
              %{
                "titleElementLevel" => "01",
                "titleText" => "Min bok",
                "subtitle" => "En roman"
              }
            ]
          }
        ])

      bin = descriptive_detail_xml(doc)
      assert bin =~ ~s|<Subtitle>En roman</Subtitle>|
    end
  end

  describe "codelist resolution" do
    test "known Thema code → {:ok, code}" do
      assert Codelists.thema("F") == {:ok, "F"}
      assert Codelists.thema("FBA") == {:ok, "FBA"}
    end

    test "unknown Thema code raises with clear message" do
      assert_raise ArgumentError, ~r/unknown_thema_code: "ZZZ"/, fn ->
        Codelists.thema("ZZZ")
      end
    end

    test "known ContributorRole code → {:ok, code}" do
      assert Codelists.contributor_role("A01") == {:ok, "A01"}
      assert Codelists.contributor_role("B06") == {:ok, "B06"}
    end

    test "unknown ContributorRole code raises" do
      assert_raise ArgumentError, ~r/unknown_contributor_role_code: "Q99"/, fn ->
        Codelists.contributor_role("Q99")
      end
    end

    test "known ProductForm code → {:ok, code}" do
      assert Codelists.product_form("BB") == {:ok, "BB"}
      assert Codelists.product_form("EB") == {:ok, "EB"}
    end

    test "unknown ProductForm code raises" do
      assert_raise ArgumentError, ~r/unknown_product_form_code: "QQ"/, fn ->
        Codelists.product_form("QQ")
      end
    end

    test "known ProductFormDetail code → {:ok, code}" do
      assert Codelists.product_form_detail("E101") == {:ok, "E101"}
    end

    test "unknown ProductFormDetail code raises" do
      assert_raise ArgumentError, ~r/unknown_product_form_detail_code: "X999"/, fn ->
        Codelists.product_form_detail("X999")
      end
    end

    test "unknown Thema code in book.themaSubjectCategory raises during build" do
      doc = Map.put(minimal_book(), "themaSubjectCategory", ["BOGUS"])

      assert_raise ArgumentError, ~r/unknown_thema_code: "BOGUS"/, fn ->
        xml(doc)
      end
    end

    test "unknown ProductForm in book.productForm raises during build" do
      doc = Map.put(minimal_book(), "productForm", "QQ")

      assert_raise ArgumentError, ~r/unknown_product_form_code: "QQ"/, fn ->
        xml(doc)
      end
    end
  end

  describe "editions" do
    @edition_book_path Path.expand("../../../../fixtures/onix/full-book.json", __DIR__)

    test "a second revised edition writes EditionType REV and EditionNumber 2 in XSD order and passes the XSD" do
      doc =
        @edition_book_path
        |> File.read!()
        |> Jason.decode!()
        |> Map.put("editionType", "REV")
        |> Map.put("editionNumber", "2")
        |> Map.put("editionVersionNumber", "1")
        |> Map.put("editionStatement", "Second edition, revised")
        |> Map.put("languages", [%{"languageRole" => "01", "languageCode" => "nob"}])

      # Export.to_string validates against the ONIX 3.0 XSD before it returns :ok.
      assert {:ok, bin} = Export.to_string(doc)

      flat = String.replace(bin, ~r/>\s+</, "><")

      assert flat =~
               "<EditionType>REV</EditionType><EditionNumber>2</EditionNumber>" <>
                 "<EditionVersionNumber>1</EditionVersionNumber>" <>
                 "<EditionStatement>Second edition, revised</EditionStatement>"

      at = fn tag -> bin |> :binary.match(tag) |> elem(0) end
      {last_contributor, _} = bin |> :binary.matches("</Contributor>") |> List.last()

      assert last_contributor < at.("<EditionType>")
      assert at.("</EditionStatement>") < at.("<Language>")
      refute bin =~ "<NoEdition"
    end

    test "noEdition true writes NoEdition and passes the XSD" do
      doc =
        @edition_book_path
        |> File.read!()
        |> Jason.decode!()
        |> Map.put("noEdition", true)

      assert {:ok, bin} = Export.to_string(doc)

      assert bin =~ "<NoEdition/>"
      refute bin =~ "<EditionType>"
      refute bin =~ "<EditionNumber>"
    end

    test "a version number without an edition number is skipped" do
      bin = descriptive_detail_xml(Map.put(minimal_book(), "editionVersionNumber", "3"))

      refute bin =~ "<EditionVersionNumber>"
    end

    test "an unknown list-21 edition type refuses with invalid_code" do
      doc = Map.put(minimal_book(), "editionType", "XXX")

      assert {:error, {:invalid_code, detail}} = Export.to_iodata(doc)
      assert detail["codelist"] == "edition_type"
      assert detail["code"] == "XXX"
    end

    test "no edition fields write nothing" do
      bin = descriptive_detail_xml(minimal_book())

      refute bin =~ "Edition"
    end
  end

  describe "languages and extents" do
    @full_book_path Path.expand("../../../../fixtures/onix/full-book.json", __DIR__)

    test "Language then Extent sit between Contributor and Subject, and pass the XSD" do
      doc =
        @full_book_path
        |> File.read!()
        |> Jason.decode!()
        |> Map.put("languages", [%{"languageRole" => "01", "languageCode" => "nob"}])
        |> Map.put("extents", [
          %{"extentType" => "00", "extentValue" => 320, "extentUnit" => "03"}
        ])

      # Export.to_string validates against the ONIX 3.0 XSD before it returns :ok.
      assert {:ok, bin} = Export.to_string(doc)

      flat = String.replace(bin, ~r/>\s+</, "><")

      assert flat =~ "<Language><LanguageRole>01</LanguageRole><LanguageCode>nob</LanguageCode>"
      assert flat =~ "<LanguageCode>nob</LanguageCode></Language>"

      assert flat =~ "<Extent><ExtentType>00</ExtentType><ExtentValue>320</ExtentValue>"
      assert flat =~ "<ExtentValue>320</ExtentValue><ExtentUnit>03</ExtentUnit></Extent>"

      at = fn tag -> bin |> :binary.match(tag) |> elem(0) end
      {last_contributor, _} = bin |> :binary.matches("</Contributor>") |> List.last()

      assert last_contributor < at.("<Language>")
      assert at.("<Language>") < at.("<Extent>")
      assert at.("<Extent>") < at.("<Subject>")
    end

    test "an entry missing a part the XSD requires is skipped" do
      doc =
        minimal_book()
        |> Map.put("languages", [%{"languageRole" => "01"}, %{"languageCode" => "nob"}])
        |> Map.put("extents", [
          %{"extentType" => "00", "extentValue" => "320"},
          %{"extentType" => "00", "extentUnit" => "03"}
        ])

      bin = descriptive_detail_xml(doc)

      refute bin =~ "<Language>"
      refute bin =~ "<Extent>"
    end
  end

  describe "product form features" do
    @feature_book_path Path.expand("../../../../fixtures/onix/full-book.json", __DIR__)

    test "ProductFormFeature sits right after ProductFormDetail and passes the XSD" do
      doc =
        @feature_book_path
        |> File.read!()
        |> Jason.decode!()
        |> Map.put("productFormFeatures", [
          %{"productFormFeatureType" => "09", "productFormFeatureValue" => "52"},
          %{
            "productFormFeatureType" => "15",
            "productFormFeatureValue" => "101A",
            "productFormFeatureDescription" => "EPUB 3"
          }
        ])

      # Export.to_string validates against the ONIX 3.0 XSD before it returns :ok.
      assert {:ok, bin} = Export.to_string(doc)

      flat = String.replace(bin, ~r/>\s+</, "><")

      assert flat =~
               "<ProductFormDetail>B102</ProductFormDetail>" <>
                 "<ProductFormFeature><ProductFormFeatureType>09</ProductFormFeatureType>" <>
                 "<ProductFormFeatureValue>52</ProductFormFeatureValue></ProductFormFeature>" <>
                 "<ProductFormFeature><ProductFormFeatureType>15</ProductFormFeatureType>" <>
                 "<ProductFormFeatureValue>101A</ProductFormFeatureValue>" <>
                 "<ProductFormFeatureDescription>EPUB 3</ProductFormFeatureDescription>" <>
                 "</ProductFormFeature><TitleDetail>"
    end

    test "a feature with no type is skipped" do
      doc =
        Map.put(minimal_book(), "productFormFeatures", [
          %{"productFormFeatureValue" => "52"},
          %{"productFormFeatureType" => "", "productFormFeatureDescription" => "Large print"}
        ])

      refute descriptive_detail_xml(doc) =~ "<ProductFormFeature"
    end
  end

  describe "e-book technical protection and usage constraints" do
    @epub_book_path Path.expand("../../../../fixtures/onix/full-book.json", __DIR__)

    test "a watermarked e-book with a 10 percent print limit sits before TitleDetail and passes the XSD" do
      doc =
        @epub_book_path
        |> File.read!()
        |> Jason.decode!()
        |> Map.merge(%{
          "productForm" => "ED",
          "productFormDetail" => "E101",
          "epubTechnicalProtection" => "02",
          "epubUsageConstraints" => [
            %{
              "epubUsageType" => "02",
              "epubUsageStatus" => "02",
              "epubUsageLimit" => %{"quantity" => "10", "epubUsageUnit" => "05"}
            },
            %{"epubUsageType" => "06", "epubUsageStatus" => "03"}
          ]
        })

      # Export.to_string validates against the ONIX 3.0 XSD before it returns :ok.
      assert {:ok, bin} = Export.to_string(doc)

      flat = String.replace(bin, ~r/>\s+</, "><")

      assert flat =~
               "<ProductFormDetail>E101</ProductFormDetail>" <>
                 "<EpubTechnicalProtection>02</EpubTechnicalProtection>" <>
                 "<EpubUsageConstraint><EpubUsageType>02</EpubUsageType>" <>
                 "<EpubUsageStatus>02</EpubUsageStatus>" <>
                 "<EpubUsageLimit><Quantity>10</Quantity><EpubUsageUnit>05</EpubUsageUnit>" <>
                 "</EpubUsageLimit></EpubUsageConstraint>" <>
                 "<EpubUsageConstraint><EpubUsageType>06</EpubUsageType>" <>
                 "<EpubUsageStatus>03</EpubUsageStatus></EpubUsageConstraint><TitleDetail>"
    end

    test "a constraint without a status and a limit without a unit are skipped" do
      doc =
        Map.put(minimal_book(), "epubUsageConstraints", [
          %{"epubUsageType" => "02"},
          %{
            "epubUsageType" => "06",
            "epubUsageStatus" => "02",
            "epubUsageLimit" => %{"quantity" => "3"}
          }
        ])

      xml = descriptive_detail_xml(doc)

      assert xml =~ "<EpubUsageType>06</EpubUsageType>"
      refute xml =~ "<EpubUsageType>02</EpubUsageType>"
      refute xml =~ "<EpubUsageLimit"
    end
  end

  describe "audiences" do
    @audience_book_path Path.expand("../../../../fixtures/onix/full-book.json", __DIR__)

    test "audience code, age range and description follow Subject in XSD order and pass the XSD" do
      doc =
        @audience_book_path
        |> File.read!()
        |> Jason.decode!()
        |> Map.put("audienceCodes", [%{"audienceCodeType" => "01", "audienceCodeValue" => "01"}])
        |> Map.put("audienceRanges", [
          %{
            "audienceRangeQualifier" => "17",
            "audienceRangePrecision" => "03",
            "audienceRangeValue" => "6"
          },
          %{
            "audienceRangeQualifier" => "17",
            "audienceRangePrecision" => "04",
            "audienceRangeValue" => "9"
          }
        ])
        |> Map.put("audienceDescription", "Children learning to read")

      # Export.to_string validates against the ONIX 3.0 XSD before it returns :ok.
      assert {:ok, bin} = Export.to_string(doc)

      flat = String.replace(bin, ~r/>\s+</, "><")

      assert flat =~
               "<Audience><AudienceCodeType>01</AudienceCodeType>" <>
                 "<AudienceCodeValue>01</AudienceCodeValue></Audience>"

      assert flat =~
               "<AudienceRange><AudienceRangeQualifier>17</AudienceRangeQualifier>" <>
                 "<AudienceRangePrecision>03</AudienceRangePrecision><AudienceRangeValue>6</AudienceRangeValue>" <>
                 "<AudienceRangePrecision>04</AudienceRangePrecision><AudienceRangeValue>9</AudienceRangeValue>" <>
                 "</AudienceRange>"

      assert flat =~ "<AudienceDescription>Children learning to read</AudienceDescription>"

      at = fn tag -> bin |> :binary.match(tag) |> elem(0) end
      {last_subject, _} = bin |> :binary.matches("</Subject>") |> List.last()

      assert last_subject < at.("<Audience>")
      assert at.("<Audience>") < at.("<AudienceRange>")
      assert at.("<AudienceRange>") < at.("<AudienceDescription>")
      assert at.("</AudienceDescription>") < at.("</DescriptiveDetail>")
    end

    test "an unknown list-29 audience code type refuses with invalid_code" do
      doc =
        Map.put(minimal_book(), "audienceCodes", [
          %{"audienceCodeType" => "99", "audienceCodeValue" => "01"}
        ])

      assert {:error, {:invalid_code, detail}} = Export.to_iodata(doc)
      assert detail["codelist"] == "audience_code_type"
      assert detail["code"] == "99"
    end

    test "type 01 resolves its value through list 28" do
      doc =
        Map.put(minimal_book(), "audienceCodes", [
          %{"audienceCodeType" => "01", "audienceCodeValue" => "99"}
        ])

      assert {:error, {:invalid_code, detail}} = Export.to_iodata(doc)
      assert detail["codelist"] == "audience_code_value"
    end

    test "no audience fields emit no audience elements" do
      bin = descriptive_detail_xml(minimal_book())

      refute bin =~ "<Audience"
    end
  end

  describe "informal xmllint sanity (formal XSD gate is WI5)" do
    @tag :xmllint
    test "minimal-book ONIXMessage is well-formed per xmllint --noout" do
      case System.find_executable("xmllint") do
        nil ->
          IO.puts(
            "xmllint not on PATH — skipping informal well-formedness check (formal XSD validation gate is WI5)"
          )

        bin_path ->
          path = Path.join(System.tmp_dir!(), "barkpark_onix_wi3_minimal.xml")
          File.write!(path, xml(minimal_book()))

          {output, exit_code} = System.cmd(bin_path, ["--noout", path], stderr_to_stdout: true)
          assert exit_code == 0, "xmllint --noout failed: " <> output
      end
    end

    @tag :xmllint
    test "full-book ONIXMessage is well-formed per xmllint --noout" do
      case System.find_executable("xmllint") do
        nil ->
          IO.puts(
            "xmllint not on PATH — skipping informal well-formedness check (formal XSD validation gate is WI5)"
          )

        bin_path ->
          doc =
            minimal_book()
            |> Map.put("productFormDetail", "B102")
            |> Map.put("themaSubjectCategory", ["FBA", "FBC"])

          path = Path.join(System.tmp_dir!(), "barkpark_onix_wi3_full.xml")
          File.write!(path, xml(doc))

          {output, exit_code} = System.cmd(bin_path, ["--noout", path], stderr_to_stdout: true)
          assert exit_code == 0, "xmllint --noout failed: " <> output
      end
    end
  end

  describe "contributor name identifiers" do
    @isni_book_path Path.expand("../../../../fixtures/onix/full-book.json", __DIR__)

    test "an ISNI writes NameType and NameIdentifier after ContributorRole, before PersonName, and passes the XSD" do
      book = @isni_book_path |> File.read!() |> Jason.decode!()
      [first | rest] = book["contributors"]

      first =
        Map.merge(first, %{
          "nameType" => "00",
          "nameIdentifiers" => [%{"nameIdType" => "16", "idValue" => "0000000121032683"}]
        })

      # Export.to_string validates against the ONIX 3.0 XSD before it returns :ok.
      assert {:ok, bin} = Export.to_string(Map.put(book, "contributors", [first | rest]))

      flat = String.replace(bin, ~r/>\s+</, "><")

      assert flat =~
               "<ContributorRole>A01</ContributorRole><NameType>00</NameType>" <>
                 "<NameIdentifier><NameIDType>16</NameIDType>" <>
                 "<IDValue>0000000121032683</IDValue></NameIdentifier>" <>
                 "<PersonName>Knut Hamsun</PersonName>"
    end

    test "an identifier without a type or a value is skipped" do
      [contributor] = minimal_book()["contributors"]

      contributor =
        Map.put(contributor, "nameIdentifiers", [
          %{"nameIdType" => "16"},
          %{"idValue" => "0000000121032683"}
        ])

      bin = descriptive_detail_xml(Map.put(minimal_book(), "contributors", [contributor]))

      refute bin =~ "<NameIdentifier>"
      refute bin =~ "<NameType>"
    end
  end
end
