defmodule Barkpark.Plugins.OnixEdit.Export.PublishingDetail do
  @moduledoc """
  Builds the ONIX 3.0 `<PublishingDetail>` block.

  Children, in XSD sequence order:

    * `<Imprint>` — from `book.publishingDetail.imprint`. Carries the
      imprint identifier (NameCodeType + IDValue, when present) followed by
      `<ImprintName>`.
    * `<Publisher>` — one element per `book.publishingDetail.publishers[]`
      entry. Includes `<PublishingRole>` (List 45, defaults to `01`
      "Publisher" when book.json omits it) and `<PublisherName>`.
    * `<CityOfPublication>`, `<CountryOfPublication>` (List 91).
    * `<PublishingStatus>` (List 64) and `<PublishingStatusNote>`; the note
      is written only after a status, as the XSD requires.
    * `<PublishingDate>` — one element per `book.publishingDetail.publishingDates[]`
      entry. `<PublishingDateRole>` defaults to `01` (Publication date) when
      book.json omits it. The `<Date>` element is emitted in compact ONIX
      `YYYYMMDD` format — ISO-8601 inputs (`YYYY-MM-DD`, `YYYY-MM-DDTHH:MM:SSZ`)
      are stripped of dashes / time component before emission.
    * `<LatestReprintNumber>`.
    * `<CopyrightStatement>` — `<CopyrightYear>` then one `<CopyrightOwner>`
      per `copyrightStatement.copyrightOwners[]` entry.
    * `<SalesRights>` — one per `book.publishingDetail.salesRights[]` entry:
      `<SalesRightsType>` (List 46), a `<Territory>` (countries List 91,
      regions List 49) and one `<SalesRestriction>` (List 71, note, start and
      end dates) per `salesRestrictions[]` entry. An entry without a type or a
      territory is skipped; the XSD makes both mandatory.

  Returns `nil` when none of the children produce output, so the Product
  orchestrator can drop the empty wrapper rather than emit `<PublishingDetail/>`
  (XSD-invalid).
  """

  alias Barkpark.Plugins.OnixEdit.Export.Codelists

  @doc """
  Build a `<PublishingDetail>` element from a book document.
  """
  @spec build(map(), keyword()) :: any() | nil
  def build(book_doc, _opts \\ []) when is_map(book_doc) do
    pd = Map.get(book_doc, "publishingDetail") || %{}

    children =
      [
        build_imprint(Map.get(pd, "imprint")),
        build_publishers(Map.get(pd, "publishers", [])),
        maybe_element(:CityOfPublication, trimmed(Map.get(pd, "cityOfPublication"))),
        maybe_element(:CountryOfPublication, trimmed(Map.get(pd, "countryOfPublication"))),
        build_publishing_status(pd),
        build_publishing_dates(Map.get(pd, "publishingDates", [])),
        maybe_element(:LatestReprintNumber, trimmed(Map.get(pd, "latestReprintNumber"))),
        build_copyright_statement(Map.get(pd, "copyrightStatement")),
        build_sales_rights(Map.get(pd, "salesRights"))
      ]
      |> List.flatten()
      |> Enum.reject(&is_nil/1)

    case children do
      [] -> nil
      _ -> XmlBuilder.element(:PublishingDetail, children)
    end
  end

  # ---- Imprint --------------------------------------------------------------

  defp build_imprint(imprint) when is_map(imprint) do
    name = Map.get(imprint, "imprintName")
    id_block = build_imprint_identifier(Map.get(imprint, "imprintIdentifier"))

    children =
      (List.wrap(id_block) ++ [maybe_element(:ImprintName, name)])
      |> Enum.reject(&is_nil/1)

    case children do
      [] -> nil
      _ -> XmlBuilder.element(:Imprint, children)
    end
  end

  defp build_imprint(_), do: nil

  defp build_imprint_identifier(id) when is_map(id) do
    type = Map.get(id, "imprintIDType")
    value = Map.get(id, "idValue")

    cond do
      blank?(type) and blank?(value) ->
        nil

      true ->
        children =
          [
            if(present?(type), do: XmlBuilder.element(:ImprintIDType, type)),
            maybe_element(:IDValue, value)
          ]
          |> Enum.reject(&is_nil/1)

        XmlBuilder.element(:ImprintIdentifier, children)
    end
  end

  defp build_imprint_identifier(_), do: nil

  # ---- Publishers (list 45) -------------------------------------------------

  defp build_publishers(list) when is_list(list) do
    list
    |> Enum.filter(&is_map/1)
    |> Enum.map(&build_publisher/1)
    |> Enum.reject(&is_nil/1)
  end

  defp build_publishers(_), do: []

  defp build_publisher(publisher) when is_map(publisher) do
    role = Map.get(publisher, "publishingRole") || "01"
    name = Map.get(publisher, "publisherName")
    id_block = build_publisher_identifier(Map.get(publisher, "publisherIdentifier"))

    role_element =
      case role do
        code when is_binary(code) and code != "" ->
          {:ok, c} = Codelists.publishing_role(code)
          XmlBuilder.element(:PublishingRole, c)

        _ ->
          nil
      end

    children =
      [role_element, id_block, maybe_element(:PublisherName, name)]
      |> List.flatten()
      |> Enum.reject(&is_nil/1)

    if blank?(name) and is_nil(id_block) do
      nil
    else
      XmlBuilder.element(:Publisher, children)
    end
  end

  defp build_publisher_identifier(id) when is_map(id) do
    type = Map.get(id, "publisherIDType")
    value = Map.get(id, "idValue")

    cond do
      blank?(type) and blank?(value) ->
        nil

      true ->
        children =
          [
            if(present?(type), do: XmlBuilder.element(:PublisherIDType, type)),
            maybe_element(:IDValue, value)
          ]
          |> Enum.reject(&is_nil/1)

        XmlBuilder.element(:PublisherIdentifier, children)
    end
  end

  defp build_publisher_identifier(_), do: nil

  # ---- PublishingStatus (list 64) ------------------------------------------

  # XSD: (PublishingStatus, PublishingStatusNote*)? — a note without a status
  # is invalid, so it is dropped.
  defp build_publishing_status(pd) do
    case trimmed(Map.get(pd, "publishingStatus")) do
      nil ->
        nil

      status ->
        [
          XmlBuilder.element(:PublishingStatus, status),
          maybe_element(:PublishingStatusNote, trimmed(Map.get(pd, "publishingStatusNote")))
        ]
    end
  end

  # ---- CopyrightStatement ---------------------------------------------------

  # XSD: (CopyrightYear+, CopyrightOwner*) | CopyrightOwner+
  defp build_copyright_statement(statement) when is_map(statement) do
    owners =
      case Map.get(statement, "copyrightOwners") do
        list when is_list(list) ->
          list |> Enum.filter(&is_map/1) |> Enum.map(&build_copyright_owner/1)

        _ ->
          []
      end

    children =
      [maybe_element(:CopyrightYear, trimmed(Map.get(statement, "copyrightYear"))) | owners]
      |> Enum.reject(&is_nil/1)

    case children do
      [] -> nil
      _ -> XmlBuilder.element(:CopyrightStatement, children)
    end
  end

  defp build_copyright_statement(_), do: nil

  # XSD: (CopyrightOwnerIdentifier+, (PersonName | CorporateName)?)
  #      | PersonName | CorporateName
  defp build_copyright_owner(owner) do
    id = Map.get(owner, "copyrightOwnerIdentifier")
    id = if is_map(id), do: id, else: %{}
    type = trimmed(Map.get(id, "copyrightOwnerIDType"))
    value = trimmed(Map.get(id, "idValue"))

    id_block =
      if type && value do
        XmlBuilder.element(:CopyrightOwnerIdentifier, [
          XmlBuilder.element(:CopyrightOwnerIDType, type),
          XmlBuilder.element(:IDValue, value)
        ])
      end

    name =
      case trimmed(Map.get(owner, "personName")) do
        nil -> maybe_element(:CorporateName, trimmed(Map.get(owner, "corporateName")))
        person -> XmlBuilder.element(:PersonName, person)
      end

    case Enum.reject([id_block, name], &is_nil/1) do
      [] -> nil
      children -> XmlBuilder.element(:CopyrightOwner, children)
    end
  end

  # ---- SalesRights (lists 46, 71, 49, 91) ----------------------------------

  # XSD: SalesRightsType, Territory, SalesRestriction*, ...
  defp build_sales_rights(list) when is_list(list) do
    list
    |> Enum.filter(&is_map/1)
    |> Enum.map(&build_sales_right/1)
    |> Enum.reject(&is_nil/1)
  end

  defp build_sales_rights(_), do: []

  defp build_sales_right(entry) do
    type = trimmed(Map.get(entry, "salesRightsType"))
    territory = build_territory(Map.get(entry, "territory"))

    if type && territory do
      {:ok, type} = Codelists.sales_rights_type(type)

      restrictions =
        case Map.get(entry, "salesRestrictions") do
          list when is_list(list) ->
            list |> Enum.filter(&is_map/1) |> Enum.map(&build_sales_restriction/1)

          _ ->
            []
        end

      XmlBuilder.element(
        :SalesRights,
        [XmlBuilder.element(:SalesRightsType, type), territory | restrictions]
        |> Enum.reject(&is_nil/1)
      )
    end
  end

  # XSD Territory is a choice:
  #   CountriesIncluded, RegionsIncluded?, RegionsExcluded?
  #   | RegionsIncluded, CountriesExcluded?, RegionsExcluded?
  # CountriesExcluded fits only the second branch, so it is dropped beside
  # CountriesIncluded. The `countries` / `regions` pickers stand in for the
  # included lists when their text fields are empty.
  defp build_territory(territory) when is_map(territory) do
    countries_in =
      code_list(territory, "countriesIncluded", "countries", &Codelists.country_code/1)

    regions_in = code_list(territory, "regionsIncluded", "regions", &Codelists.region_code/1)
    countries_out = code_list(territory, "countriesExcluded", nil, &Codelists.country_code/1)
    regions_out = code_list(territory, "regionsExcluded", nil, &Codelists.region_code/1)

    children =
      cond do
        countries_in ->
          [
            XmlBuilder.element(:CountriesIncluded, countries_in),
            maybe_element(:RegionsIncluded, regions_in),
            maybe_element(:RegionsExcluded, regions_out)
          ]

        regions_in ->
          [
            XmlBuilder.element(:RegionsIncluded, regions_in),
            maybe_element(:CountriesExcluded, countries_out),
            maybe_element(:RegionsExcluded, regions_out)
          ]

        true ->
          []
      end

    case Enum.reject(children, &is_nil/1) do
      [] -> nil
      kids -> XmlBuilder.element(:Territory, kids)
    end
  end

  defp build_territory(_), do: nil

  # A space-separated code list, each code checked against its list; `nil`
  # when empty.
  defp code_list(map, text_key, picker_key, resolve) do
    text = trimmed(Map.get(map, text_key))
    picks = if picker_key, do: Map.get(map, picker_key)

    codes =
      cond do
        text -> String.split(text)
        is_list(picks) -> picks |> Enum.map(&trimmed/1) |> Enum.reject(&is_nil/1)
        true -> []
      end

    case codes do
      [] ->
        nil

      _ ->
        codes
        |> Enum.map(fn code ->
          {:ok, c} = resolve.(code)
          c
        end)
        |> Enum.join(" ")
    end
  end

  # XSD: SalesRestrictionType, SalesOutlet*, SalesRestrictionNote*,
  #      StartDate?, EndDate?
  defp build_sales_restriction(restriction) do
    case trimmed(Map.get(restriction, "salesRestrictionType")) do
      nil ->
        nil

      type ->
        {:ok, type} = Codelists.sales_restriction_type(type)

        XmlBuilder.element(
          :SalesRestriction,
          [
            XmlBuilder.element(:SalesRestrictionType, type),
            maybe_element(
              :SalesRestrictionNote,
              trimmed(Map.get(restriction, "salesRestrictionNote"))
            ),
            dated_element(:StartDate, Map.get(restriction, "startDate")),
            dated_element(:EndDate, Map.get(restriction, "endDate"))
          ]
          |> Enum.reject(&is_nil/1)
        )
    end
  end

  defp dated_element(tag, value) do
    case format_compact_date(value) do
      nil -> nil
      compact -> build_date_element(tag, compact)
    end
  end

  # ---- PublishingDate (list 163) --------------------------------------------

  defp build_publishing_dates(list) when is_list(list) do
    list
    |> Enum.filter(&is_map/1)
    |> Enum.map(&build_publishing_date/1)
    |> Enum.reject(&is_nil/1)
  end

  defp build_publishing_dates(_), do: []

  defp build_publishing_date(item) when is_map(item) do
    role = Map.get(item, "publishingDateRole") || "01"
    date = Map.get(item, "date")

    case format_compact_date(date) do
      nil ->
        nil

      compact ->
        {:ok, role_code} = Codelists.publishing_date_role(role)

        XmlBuilder.element(:PublishingDate, [
          XmlBuilder.element(:PublishingDateRole, role_code),
          build_date_element(compact)
        ])
    end
  end

  @doc """
  Build a `<Date>` element from an ISO or compact date, or `nil` when blank.
  Shared with `ProductSupply` for `<MarketDate>` and `<SupplyDate>`.
  """
  @spec date_element(term()) :: any() | nil
  def date_element(value) do
    case format_compact_date(value) do
      nil -> nil
      compact -> build_date_element(compact)
    end
  end

  # ONIX List 55 (Date format), per the vendored reference XSD
  # (`priv/onix/onix-3.0/ONIX_BookProduct_CodeLists.xsd`, List55):
  #   "00" YYYYMMDD · "01" YYYYMM · "05" YYYY.
  # The absent-attribute default is "00" (YYYYMMDD), so a partial 4- or 6-digit
  # `<Date>` with NO `dateformat` attribute is mis-parsed as YYYYMMDD downstream.
  # Stamp the attribute for partial dates; a full 8-digit date needs none (it
  # matches the "00" default).
  defp build_date_element(tag \\ :Date, compact) do
    case date_format_code(compact) do
      nil -> XmlBuilder.element(tag, compact)
      code -> XmlBuilder.element(tag, %{dateformat: code}, compact)
    end
  end

  defp date_format_code(compact) do
    case String.length(compact) do
      4 -> "05"
      6 -> "01"
      _ -> nil
    end
  end

  # Strip dashes / time component from ISO `YYYY-MM-DD[THH:MM:SS]` to ONIX
  # compact `YYYYMMDD`. Returns `nil` for blanks/non-strings.
  defp format_compact_date(value) when is_binary(value) do
    trimmed = String.trim(value)

    cond do
      trimmed == "" ->
        nil

      true ->
        date_part = trimmed |> String.split("T", parts: 2) |> List.first()
        compact = String.replace(date_part, "-", "")
        if compact == "", do: nil, else: compact
    end
  end

  defp format_compact_date(_), do: nil

  # ---- Helpers --------------------------------------------------------------

  defp maybe_element(_tag, blank) when blank in [nil, ""], do: nil
  defp maybe_element(tag, value) when is_binary(value), do: XmlBuilder.element(tag, value)
  defp maybe_element(tag, value), do: XmlBuilder.element(tag, to_string(value))

  defp trimmed(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      v -> v
    end
  end

  defp trimmed(value) when is_integer(value), do: Integer.to_string(value)
  defp trimmed(_), do: nil

  defp blank?(nil), do: true
  defp blank?(""), do: true
  defp blank?(value) when is_binary(value), do: String.trim(value) == ""
  defp blank?(_), do: false

  defp present?(value), do: not blank?(value)
end
