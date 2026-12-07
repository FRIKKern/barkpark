defmodule Barkpark.Plugins.OnixEdit.Export.DescriptiveDetail do
  @moduledoc """
  Builder for the ONIX 3.0 `<DescriptiveDetail>` block.

  It builds the sub-blocks below (`<ProductIdentifier>` sits at the Product
  level, not under DescriptiveDetail, and is built by
  `Barkpark.Plugins.OnixEdit.Export.product_identifiers/1`):

    1. `<ProductComposition>` — fixed `"00"` (single-item retail product) for
       v1; book.json does not surface this knob today.
    2. `<ProductForm>` — book.json `productForm` resolved through code list 150.
    3. `<ProductFormDetail>` — zero-or-more book.json `productFormDetail`
       (single value or list) resolved through list 175.
       `<ProductFormFeature>*` — book.json `productFormFeatures[]` (type list
       79, e.g. accessibility or EPUB version), right after the details in XSD
       order. Codes pass through unchecked; an entry with no type is skipped.
       `<EpubTechnicalProtection>*` (list 144) / `<EpubUsageConstraint>*` —
       book.json `epubTechnicalProtection` and `epubUsageConstraints[]` (type
       list 145, status list 146, an optional `epubUsageLimit` of quantity +
       unit list 147), after the features and before TitleDetail in XSD
       order. Codes pass through unchecked; a constraint missing its type or
       status, or a limit missing its quantity or unit, is skipped.
    4. `<TitleDetail>` — derived from the first entry of book.json
       `titleDetails[]`, which carries `titleStatement` + `titleElements[]`
       composites; v1 emits a single `<TitleDetail>` with `<TitleType>01</TitleType>`.
    5. `<Contributor>+` — one element per book.json `contributors[]` entry,
       carrying SequenceNumber, ContributorRole (list 17), the PersonName name
       parts (PersonName / NamesBeforeKey / KeyNames / NamesAfterKey).
    6. `<EditionType>*` (list 21) / `<EditionNumber>` / `<EditionVersionNumber>`
       / `<EditionStatement>`, or `<NoEdition/>` when book.json `noEdition` is
       true (the XSD makes the two a choice, so `noEdition` wins), in XSD
       order (gp.editions) after the contributors. A version number without
       an edition number is skipped: the XSD requires the number before it.
    7. `<Language>*` / `<Extent>*` — book.json `languages[]` and `extents[]`,
       in XSD order (gp.languages, gp.extents) before the subjects. An entry
       missing a part the XSD requires (role + code; type + value + unit) is
       skipped.
    8. `<Subject>+` — Boss Q3 convention: first Thema in
       `themaSubjectCategory[]` → `<Subject>` with an empty `<MainSubject/>`
       flag as its first child, then `<SubjectSchemeIdentifier>93`. Remaining
       Thema codes → `<Subject>` without the MainSubject flag. ONIX 3.0 XSD
       models `MainSubject` as a child of `<Subject>`, not a sibling. Free-form
       `subjects[]` entries (book.json Subject composite) are passed through
       unchanged after the Thema set.
    9. `<Audience>*` / `<AudienceRange>*` / `<AudienceDescription>` — book.json
       `audienceCodes[]` (type list 29; the value through list 28 when the type
       is `01`), `audienceRanges[]` (qualifier list 30, precision list 31) and
       `audienceDescription`, in XSD order (gp.audiences) after the subjects.

  Sub-blocks for which book.json declares no value are silently skipped — empty
  `<DescriptiveDetail/>` is preferable to a wall of empty tags. Unknown
  codelist values raise via `Barkpark.Plugins.OnixEdit.Export.Codelists`;
  silent fall-through is unsafe (XSD gate would catch it much later).
  """

  alias Barkpark.Plugins.OnixEdit.Export.Codelists

  @doc """
  Build the `<DescriptiveDetail>` element from a book document map.

  Returns an `XmlBuilder` element (not iodata). Returns `nil` if no
  child sub-block produced output — caller should filter nils so an empty
  block does not leak into Product.
  """
  @spec build(map(), keyword()) :: any() | nil
  def build(book_doc, _opts \\ []) when is_map(book_doc) do
    children =
      [
        product_composition(book_doc),
        product_form(book_doc),
        product_form_detail(book_doc),
        product_form_features(book_doc),
        epub_technical_protection(book_doc),
        epub_usage_constraints(book_doc),
        title_detail(book_doc),
        contributors(book_doc),
        editions(book_doc),
        languages(book_doc),
        extents(book_doc),
        subjects(book_doc),
        audiences(book_doc),
        audience_ranges(book_doc),
        audience_description(book_doc)
      ]
      |> List.flatten()
      |> Enum.reject(&is_nil/1)

    case children do
      [] -> nil
      _ -> XmlBuilder.element(:DescriptiveDetail, children)
    end
  end

  # ---- ProductComposition (list 2) -------------------------------------------

  @doc false
  def product_composition(_book_doc) do
    XmlBuilder.element(:ProductComposition, "00")
  end

  # ---- ProductForm (list 150) -----------------------------------------------

  @doc false
  def product_form(book_doc) do
    case Map.get(book_doc, "productForm") do
      blank when blank in [nil, ""] ->
        nil

      code when is_binary(code) ->
        {:ok, code} = Codelists.product_form(code)
        XmlBuilder.element(:ProductForm, code)
    end
  end

  # ---- ProductFormDetail (list 175) -----------------------------------------

  @doc false
  def product_form_detail(book_doc) do
    case Map.get(book_doc, "productFormDetail") do
      blank when blank in [nil, ""] ->
        nil

      code when is_binary(code) ->
        [build_product_form_detail(code)]

      codes when is_list(codes) ->
        codes
        |> Enum.reject(&(&1 in [nil, ""]))
        |> Enum.map(&build_product_form_detail/1)
    end
  end

  defp build_product_form_detail(code) when is_binary(code) do
    {:ok, code} = Codelists.product_form_detail(code)
    XmlBuilder.element(:ProductFormDetail, code)
  end

  # ---- ProductFormFeature (list 79) ----------------------------------------

  # Codes pass through unchecked: list 79 values point at many other lists
  # (196 accessibility, 220 EPUB version) and the XSD checks the type.
  @doc false
  def product_form_features(book_doc) do
    book_doc
    |> list_of_maps("productFormFeatures")
    |> Enum.map(fn feature ->
      type = Map.get(feature, "productFormFeatureType")

      if present?(type) do
        XmlBuilder.element(
          :ProductFormFeature,
          Enum.reject(
            [
              XmlBuilder.element(:ProductFormFeatureType, trimmed(type)),
              maybe_element(
                :ProductFormFeatureValue,
                Map.get(feature, "productFormFeatureValue")
              ),
              maybe_element(
                :ProductFormFeatureDescription,
                Map.get(feature, "productFormFeatureDescription")
              )
            ],
            &is_nil/1
          )
        )
      end
    end)
  end

  # ---- EpubTechnicalProtection (list 144) / EpubUsageConstraint ------------

  # A single code or a list (the importer keeps several as a list).
  @doc false
  def epub_technical_protection(book_doc) do
    book_doc
    |> Map.get("epubTechnicalProtection")
    |> List.wrap()
    |> Enum.filter(&(is_binary(&1) and present?(&1)))
    |> Enum.map(&XmlBuilder.element(:EpubTechnicalProtection, String.trim(&1)))
  end

  @doc false
  def epub_usage_constraints(book_doc) do
    book_doc
    |> list_of_maps("epubUsageConstraints")
    |> Enum.map(fn constraint ->
      type = Map.get(constraint, "epubUsageType")
      status = Map.get(constraint, "epubUsageStatus")

      if present?(type) and present?(status) do
        limits =
          constraint
          |> Map.get("epubUsageLimit")
          |> List.wrap()
          |> Enum.filter(&is_map/1)
          |> Enum.map(&build_epub_usage_limit/1)

        XmlBuilder.element(
          :EpubUsageConstraint,
          [
            XmlBuilder.element(:EpubUsageType, trimmed(type)),
            XmlBuilder.element(:EpubUsageStatus, trimmed(status))
            | Enum.reject(limits, &is_nil/1)
          ]
        )
      end
    end)
  end

  defp build_epub_usage_limit(limit) do
    quantity = Map.get(limit, "quantity")
    unit = Map.get(limit, "epubUsageUnit")

    if present?(quantity) and present?(unit) do
      XmlBuilder.element(:EpubUsageLimit, [
        XmlBuilder.element(:Quantity, quantity |> to_string() |> String.trim()),
        XmlBuilder.element(:EpubUsageUnit, trimmed(unit))
      ])
    end
  end

  # ---- TitleDetail ----------------------------------------------------------

  @doc false
  def title_detail(book_doc) do
    case Map.get(book_doc, "titleDetails") do
      list when is_list(list) and list != [] ->
        list
        |> Enum.reject(&(!is_map(&1)))
        |> Enum.map(&build_title_detail/1)

      _ ->
        nil
    end
  end

  defp build_title_detail(title_detail) when is_map(title_detail) do
    title_type = Map.get(title_detail, "titleType") || "01"
    elements = Map.get(title_detail, "titleElements") || []

    title_elements =
      elements
      |> Enum.filter(&is_map/1)
      |> Enum.map(&build_title_element/1)
      |> Enum.reject(&is_nil/1)

    if title_elements == [] do
      nil
    else
      XmlBuilder.element(
        :TitleDetail,
        [XmlBuilder.element(:TitleType, title_type) | title_elements]
      )
    end
  end

  defp build_title_element(element) when is_map(element) do
    level = Map.get(element, "titleElementLevel") || "01"
    title_text = Map.get(element, "titleText")
    subtitle = Map.get(element, "subtitle")

    children =
      [
        XmlBuilder.element(:TitleElementLevel, level),
        if(present?(title_text), do: XmlBuilder.element(:TitleText, title_text)),
        if(present?(subtitle), do: XmlBuilder.element(:Subtitle, subtitle))
      ]
      |> Enum.reject(&is_nil/1)

    if Enum.any?(children, &is_title_text_or_subtitle?/1) do
      XmlBuilder.element(:TitleElement, children)
    else
      nil
    end
  end

  defp is_title_text_or_subtitle?({:TitleText, _, _}), do: true
  defp is_title_text_or_subtitle?({:Subtitle, _, _}), do: true
  defp is_title_text_or_subtitle?(_), do: false

  # ---- Contributors (list 17) -----------------------------------------------

  @doc false
  def contributors(book_doc) do
    case Map.get(book_doc, "contributors") do
      list when is_list(list) and list != [] ->
        list
        |> Enum.with_index(1)
        |> Enum.map(fn {c, idx} -> build_contributor(c, idx) end)
        |> Enum.reject(&is_nil/1)

      _ ->
        nil
    end
  end

  defp build_contributor(contributor, default_seq) when is_map(contributor) do
    seq = Map.get(contributor, "sequenceNumber") || to_string(default_seq)
    role = Map.get(contributor, "contributorRole")

    role_element =
      case role do
        nil ->
          nil

        "" ->
          nil

        code when is_binary(code) ->
          {:ok, code} = Codelists.contributor_role(code)
          XmlBuilder.element(:ContributorRole, code)
      end

    name_elements = build_name_block(contributor)

    # ONIX order: ContributorRole, NameType, NameIdentifier*, then the name.
    name_type = maybe_element(:NameType, Map.get(contributor, "nameType"))
    identity = [name_type | name_identifiers(contributor)]

    children =
      [XmlBuilder.element(:SequenceNumber, seq), role_element | identity ++ name_elements]
      |> Enum.reject(&is_nil/1)

    # A contributor with neither role nor any name block is meaningless — skip.
    if role_element == nil and name_elements == [] do
      nil
    else
      XmlBuilder.element(:Contributor, children)
    end
  end

  defp build_contributor(_, _), do: nil

  # An identifier the XSD would refuse (no type or no value) is skipped.
  defp name_identifiers(contributor) do
    contributor
    |> list_of_maps("nameIdentifiers")
    |> Enum.filter(&(present?(&1["nameIdType"]) and present?(&1["idValue"])))
    |> Enum.map(fn id ->
      XmlBuilder.element(
        :NameIdentifier,
        Enum.reject(
          [
            maybe_element(:NameIDType, id["nameIdType"]),
            maybe_element(:IDTypeName, id["idTypeName"]),
            maybe_element(:IDValue, id["idValue"])
          ],
          &is_nil/1
        )
      )
    end)
  end

  defp build_name_block(contributor) do
    person_name = Map.get(contributor, "personName")
    corporate = Map.get(contributor, "corporateName")

    cond do
      is_map(person_name) ->
        person_name_elements(person_name)

      is_map(corporate) ->
        corporate_name_elements(corporate)

      true ->
        []
    end
  end

  defp person_name_elements(map) do
    [
      maybe_element(:PersonName, Map.get(map, "personName")),
      maybe_element(:PersonNameInverted, Map.get(map, "personNameInverted")),
      maybe_element(:TitlesBeforeNames, Map.get(map, "titlesBeforeNames")),
      maybe_element(:NamesBeforeKey, Map.get(map, "namesBeforeKey")),
      maybe_element(:PrefixToKey, Map.get(map, "prefixToKey")),
      maybe_element(:KeyNames, Map.get(map, "keyNames")),
      maybe_element(:NamesAfterKey, Map.get(map, "namesAfterKey")),
      maybe_element(:SuffixToKey, Map.get(map, "suffixToKey")),
      maybe_element(:LettersAfterNames, Map.get(map, "lettersAfterNames")),
      maybe_element(:TitlesAfterNames, Map.get(map, "titlesAfterNames"))
    ]
    |> Enum.reject(&is_nil/1)
  end

  defp corporate_name_elements(map) do
    [
      maybe_element(:CorporateName, Map.get(map, "corporateName")),
      maybe_element(:CorporateNameInverted, Map.get(map, "corporateNameInverted"))
    ]
    |> Enum.reject(&is_nil/1)
  end

  # ---- Editions (list 21) ----------------------------------------------------

  @doc false
  def editions(book_doc) do
    if Map.get(book_doc, "noEdition") == true do
      XmlBuilder.element(:NoEdition)
    else
      number = maybe_element(:EditionNumber, trimmed(Map.get(book_doc, "editionNumber")))

      version = Map.get(book_doc, "editionVersionNumber")
      version = if number, do: maybe_element(:EditionVersionNumber, trimmed(version))

      edition_types(book_doc) ++
        [
          number,
          version,
          maybe_element(:EditionStatement, trimmed(Map.get(book_doc, "editionStatement")))
        ]
    end
  end

  defp edition_types(book_doc) do
    book_doc
    |> Map.get("editionType")
    |> List.wrap()
    |> Enum.filter(&(is_binary(&1) and present?(&1)))
    |> Enum.map(fn code ->
      {:ok, code} = Codelists.edition_type(String.trim(code))
      code
    end)
    |> Enum.uniq()
    |> Enum.map(&XmlBuilder.element(:EditionType, &1))
  end

  defp trimmed(value) when is_binary(value), do: String.trim(value)
  defp trimmed(value), do: value

  # ---- Languages (list 22/74) and Extents (list 23/24) -----------------------

  @doc false
  def languages(book_doc) do
    book_doc
    |> list_of_maps("languages")
    |> Enum.map(fn lang ->
      children = [
        maybe_element(:LanguageRole, Map.get(lang, "languageRole")),
        maybe_element(:LanguageCode, Map.get(lang, "languageCode")),
        maybe_element(:CountryCode, Map.get(lang, "countryCode")),
        maybe_element(:RegionCode, Map.get(lang, "regionCode")),
        maybe_element(:ScriptCode, Map.get(lang, "scriptCode"))
      ]

      case children do
        [nil | _] -> nil
        [_, nil | _] -> nil
        _ -> XmlBuilder.element(:Language, Enum.reject(children, &is_nil/1))
      end
    end)
  end

  @doc false
  def extents(book_doc) do
    book_doc
    |> list_of_maps("extents")
    |> Enum.map(fn extent ->
      type = maybe_element(:ExtentType, Map.get(extent, "extentType"))
      value = maybe_element(:ExtentValue, Map.get(extent, "extentValue"))
      roman = maybe_element(:ExtentValueRoman, Map.get(extent, "extentValueRoman"))
      unit = maybe_element(:ExtentUnit, Map.get(extent, "extentUnit"))

      if type && unit && (value || roman) do
        XmlBuilder.element(:Extent, Enum.reject([type, value, roman, unit], &is_nil/1))
      end
    end)
  end

  defp list_of_maps(book_doc, key) do
    case Map.get(book_doc, key) do
      list when is_list(list) -> Enum.filter(list, &is_map/1)
      _ -> []
    end
  end

  # ---- Subjects (Thema list 93 + free-form Subject) -------------------------

  @doc false
  def subjects(book_doc) do
    thema_codes =
      book_doc
      |> Map.get("themaSubjectCategory", [])
      |> Enum.filter(&(is_binary(&1) and &1 != ""))

    free_subjects = Map.get(book_doc, "subjects", [])

    thema_elements =
      case thema_codes do
        [] ->
          []

        [first | rest] ->
          {:ok, first_code} = Codelists.thema(first)

          main =
            XmlBuilder.element(:Subject, [
              XmlBuilder.element(:MainSubject),
              XmlBuilder.element(:SubjectSchemeIdentifier, "93"),
              XmlBuilder.element(:SubjectSchemeVersion, "1.6"),
              XmlBuilder.element(:SubjectCode, first_code)
            ])

          rest_elems =
            Enum.map(rest, fn code ->
              {:ok, c} = Codelists.thema(code)

              XmlBuilder.element(:Subject, [
                XmlBuilder.element(:SubjectSchemeIdentifier, "93"),
                XmlBuilder.element(:SubjectSchemeVersion, "1.6"),
                XmlBuilder.element(:SubjectCode, c)
              ])
            end)

          [main | rest_elems]
      end

    free_elements =
      free_subjects
      |> Enum.filter(&is_map/1)
      |> Enum.map(&build_free_subject/1)
      |> Enum.reject(&is_nil/1)

    case thema_elements ++ free_elements do
      [] -> nil
      list -> list
    end
  end

  defp build_free_subject(subject) when is_map(subject) do
    children =
      [
        if(Map.get(subject, "mainSubject") == true,
          do: XmlBuilder.element(:MainSubject)
        ),
        maybe_element(:SubjectSchemeIdentifier, Map.get(subject, "subjectSchemeIdentifier")),
        maybe_element(:SubjectSchemeName, Map.get(subject, "subjectSchemeName")),
        maybe_element(:SubjectSchemeVersion, Map.get(subject, "subjectSchemeVersion")),
        maybe_element(:SubjectCode, Map.get(subject, "subjectCode")),
        maybe_element(:SubjectHeadingText, Map.get(subject, "subjectHeadingText"))
      ]
      |> Enum.reject(&is_nil/1)

    case children do
      [] -> nil
      _ -> XmlBuilder.element(:Subject, children)
    end
  end

  # ---- Audiences (lists 28/29, 30/31) ----------------------------------------

  @doc false
  def audiences(book_doc) do
    book_doc
    |> list_of_maps("audienceCodes")
    |> Enum.map(fn audience ->
      type = Map.get(audience, "audienceCodeType")
      value = Map.get(audience, "audienceCodeValue")

      # The XSD requires a type and (without heading text) a value.
      if present?(type) and present?(value) do
        {:ok, type} = Codelists.audience_code_type(type)

        {:ok, value} =
          if type == "01", do: Codelists.audience_code_value(value), else: {:ok, value}

        XmlBuilder.element(
          :Audience,
          Enum.reject(
            [
              XmlBuilder.element(:AudienceCodeType, type),
              maybe_element(:AudienceCodeTypeName, Map.get(audience, "audienceCodeTypeName")),
              maybe_element(:AudienceCodeValue, value)
            ],
            &is_nil/1
          )
        )
      end
    end)
  end

  # book.json holds one precision + value per entry; ONIX allows a From/To pair
  # in one <AudienceRange>. A "from" (03) entry followed by a "to" (04) entry
  # with the same qualifier becomes one range, so ages 6-9 is one element.
  @doc false
  def audience_ranges(book_doc) do
    book_doc
    |> list_of_maps("audienceRanges")
    |> Enum.flat_map(fn range ->
      qualifier = Map.get(range, "audienceRangeQualifier")
      precision = Map.get(range, "audienceRangePrecision")
      value = Map.get(range, "audienceRangeValue")

      if present?(qualifier) and present?(precision) and present?(value) do
        {:ok, qualifier} = Codelists.audience_range_qualifier(qualifier)
        {:ok, precision} = Codelists.audience_range_precision(precision)
        [{qualifier, precision, value}]
      else
        []
      end
    end)
    |> pair_ranges()
  end

  defp pair_ranges([{q, "03", from}, {q, "04", to} | rest]),
    do: [range_element(q, [{"03", from}, {"04", to}]) | pair_ranges(rest)]

  defp pair_ranges([{q, p, v} | rest]), do: [range_element(q, [{p, v}]) | pair_ranges(rest)]
  defp pair_ranges([]), do: []

  defp range_element(qualifier, pairs) do
    XmlBuilder.element(
      :AudienceRange,
      [
        XmlBuilder.element(:AudienceRangeQualifier, qualifier)
        | Enum.flat_map(pairs, fn {precision, value} ->
            [
              XmlBuilder.element(:AudienceRangePrecision, precision),
              maybe_element(:AudienceRangeValue, value)
            ]
          end)
      ]
    )
  end

  @doc false
  def audience_description(book_doc) do
    case Map.get(book_doc, "audienceDescription") do
      text when is_binary(text) ->
        if present?(text), do: XmlBuilder.element(:AudienceDescription, text)

      _ ->
        nil
    end
  end

  # ---- Helpers --------------------------------------------------------------

  defp maybe_element(_tag, blank) when blank in [nil, ""], do: nil
  defp maybe_element(tag, value) when is_binary(value), do: XmlBuilder.element(tag, value)
  defp maybe_element(tag, value), do: XmlBuilder.element(tag, to_string(value))

  defp present?(nil), do: false
  defp present?(""), do: false
  defp present?(value) when is_binary(value), do: String.trim(value) != ""
  defp present?(_), do: true
end
