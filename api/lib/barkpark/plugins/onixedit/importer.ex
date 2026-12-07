defmodule Barkpark.Plugins.OnixEdit.Importer do
  @moduledoc """
  Import ONIX 3.0 XML into barkpark book document content maps.

  The inverse of `Barkpark.Plugins.OnixEdit.Export`. For each `<Product>` in
  the input XML, produces a content map that round-trips byte-stably back
  through the exporter (modulo `<SentDateTime>`).

  ## Mapping shape

  ONIX nests most book-level fields inside `<DescriptiveDetail>`. The
  exporter flattens them into top-level book.json fields
  (`productForm`, `productFormDetail`, `titleDetails`, `contributors`,
  `languages`, `extents`, `themaSubjectCategory`, `subjects`). This
  importer mirrors that flattening: `<DescriptiveDetail>` children become
  siblings of top-level Product fields, not a nested map.

  ## Limitations

  - Unknown ONIX elements are silently skipped. They re-emerge from the
    exporter only if they were in the mapping table to begin with.
  - `<Text language="...">` round-trips only the language present in the XML.
    A book.json with both `nob` and `eng` text will export `nob` (default
    chain), and the import will only know about `nob`. That's lossy on the
    JSON→XML→JSON axis but byte-stable on the XML→JSON→XML axis (which is
    what the round-trip test asserts).
  """

  import SweetXml
  require Record

  Record.defrecordp(
    :xml_element,
    :xmlElement,
    Record.extract(:xmlElement, from_lib: "xmerl/include/xmerl.hrl")
  )

  Record.defrecordp(
    :xml_text,
    :xmlText,
    Record.extract(:xmlText, from_lib: "xmerl/include/xmerl.hrl")
  )

  # Elements inside an XHTML `<Text>` that start a new line in the imported text.
  @text_block_tags ~w(p div li ul ol br h1 h2 h3 h4 h5 h6 blockquote dt dd tr)
  # Marks a line break while walking markup; NUL can never occur in XML text.
  @text_break <<0>>

  # `<Language>` / `<Extent>` / `<ProductFormFeature>` children, in XSD order (see put_composites/4).
  @language_children ~w(LanguageRole LanguageCode CountryCode RegionCode ScriptCode)
  @extent_children ~w(ExtentType ExtentValue ExtentValueRoman ExtentUnit)
  @product_form_feature_children ~w(ProductFormFeatureType ProductFormFeatureValue ProductFormFeatureDescription)

  # ONIX 3.0 reference messages declare `xmlns="http://ns.editeur.org/onix/3.0/reference"`
  # as the default namespace on `<ONIXMessage>`. Threading namespace bindings
  # through every SweetXml xpath is verbose and error-prone, so we strip the
  # default xmlns declaration before parsing and run plain xpaths. The
  # exporter emits a single default xmlns (no prefixes) so this is safe.
  @onix_xmlns_re ~r/\s+xmlns="http:\/\/ns\.editeur\.org\/onix\/3\.0\/reference"/

  # Security: publisher-supplied ONIX is untrusted. A `<!DOCTYPE …>` block is
  # the entry point for both the billion-laughs internal-entity memory DoS
  # (`<!ENTITY lol "&lol1;&lol1;…">`) and XXE external-entity/file disclosure
  # (`<!ENTITY x SYSTEM "file:///etc/passwd">`). Legitimate ONIX 3.0 reference
  # messages (and everything this exporter emits) carry NO DOCTYPE, so we
  # reject any document declaring one — fail closed before xmerl ever sees it.
  @doctype_re ~r/<!DOCTYPE/i

  @doc """
  Parse an ONIX 3.0 XML binary and return `{:ok, products}` where each
  product is a content map matching the shape of
  `test/fixtures/onix/full-book.json`. The map includes `_publishedId`
  (parsed from `<RecordReference>`, with the host prefix stripped) so the
  exporter can reconstruct the same `<RecordReference>` on re-export.
  """
  @spec parse(binary()) :: {:ok, [map()]} | {:error, term()}
  def parse(xml) when is_binary(xml) do
    if Regex.match?(@doctype_re, xml) do
      {:error, {:xml_parse_failed, "DOCTYPE/DTD is not permitted in ONIX input"}}
    else
      products =
        xml
        |> strip_default_namespace()
        # `dtd: :none` is SweetXml's entity-hardening switch: it installs a
        # `fetch_fun` that refuses external-entity fetches (blocks XXE) and a
        # rules write-fn that raises on any internal `<!ENTITY>` declaration
        # before it can be expanded (blocks the billion-laughs DoS). The
        # DOCTYPE guard above is the fail-closed first line; this is xmerl-level
        # defense-in-depth. `namespace_conformant: false` keeps the existing
        # default-xmlns strip + plain-xpath parsing working unchanged.
        |> SweetXml.parse(namespace_conformant: false, dtd: :none)
        |> xpath(~x"//Product"l)
        |> Enum.map(&parse_product/1)

      {:ok, products}
    end
  rescue
    error ->
      {:error, {:xml_parse_failed, Exception.message(error)}}
  end

  @typedoc """
  A per-product failure recorded by `parse_feed/1`: the 1-based position of
  the `<Product>` node in the feed, and a human-readable reason.
  """
  @type feed_error :: %{index: pos_integer(), reason: String.t()}

  @doc """
  Resilient sibling of `parse/1`.

  `parse/1` maps every `<Product>` node under ONE function-level `rescue`, so
  a single bad node discards the entire publisher feed — and its `rescue`
  does not catch `exit`, which is what xmerl actually does on a malformed
  character reference or an undeclared entity (`&nbsp;` is the common one in
  real publisher ONIX). `parse_feed/1` fixes both: it isolates each
  `<Product>` node behind its own `try`, and it catches `exit`/`throw` as
  well as `raise` at the document level.

  Returns:

    * `{:ok, %{products: [map()], skipped: non_neg_integer(), errors: [feed_error()]}}`
      when at least one product parsed. `skipped` counts the nodes that did
      not, and `errors` names each one by position so an operator can find it
      in the source feed.
    * `{:error, :no_products}` — the document parsed but declared no
      `<Product>` at all (a mis-fetched or empty feed).
    * `{:error, {:all_products_failed, errors}}` — every `<Product>` failed.
    * `{:error, {:xml_parse_failed, reason}}` — the document itself is not
      usable (DOCTYPE, malformed XML, bad entity).

  `parse/1` is deliberately left untouched so its existing callers carry zero
  risk from this addition.

  ## Options

    * `:product_parser` — a 1-arity fun applied to each `<Product>` node
      instead of the built-in walk. This exists for fault injection: every
      helper in the built-in walk has a defensive catch-all clause, so no
      real ONIX fixture makes it raise, and the per-node isolation cannot
      otherwise be exercised by a test. It is defense-in-depth against a
      FUTURE non-defensive helper, and this option is how that arm stays
      covered rather than being asserted about and never run.
  """
  @spec parse_feed(binary(), keyword()) ::
          {:ok, %{products: [map()], skipped: non_neg_integer(), errors: [feed_error()]}}
          | {:error, :no_products}
          | {:error, {:all_products_failed, [feed_error()]}}
          | {:error, {:xml_parse_failed, term()}}
  def parse_feed(xml, opts \\ []) when is_binary(xml) do
    parser = Keyword.get(opts, :product_parser, &parse_product/1)

    with {:ok, nodes} <- product_nodes(xml) do
      nodes
      |> Enum.with_index(1)
      |> Enum.reduce(%{products: [], errors: []}, fn {node, index}, acc ->
        case isolated_parse(parser, node, index) do
          {:ok, product} -> %{acc | products: [product | acc.products]}
          {:error, error} -> %{acc | errors: [error | acc.errors]}
        end
      end)
      |> finish_feed()
    end
  end

  defp product_nodes(xml) do
    if Regex.match?(@doctype_re, xml) do
      {:error, {:xml_parse_failed, "DOCTYPE/DTD is not permitted in ONIX input"}}
    else
      nodes =
        xml
        |> strip_default_namespace()
        |> SweetXml.parse(namespace_conformant: false, dtd: :none)
        |> xpath(~x"//Product"l)

      case nodes do
        [] -> {:error, :no_products}
        nodes -> {:ok, nodes}
      end
    end
  rescue
    error -> {:error, {:xml_parse_failed, Exception.message(error)}}
  catch
    # xmerl signals a malformed character reference or an undeclared entity
    # with `exit`, not a raise — `parse/1`'s `rescue` misses it entirely and
    # the crash escapes to the caller.
    :exit, reason -> {:error, {:xml_parse_failed, format_reason(reason)}}
    :throw, value -> {:error, {:xml_parse_failed, format_reason(value)}}
  end

  defp isolated_parse(parser, node, index) do
    {:ok, parser.(node)}
  rescue
    error -> {:error, %{index: index, reason: Exception.message(error)}}
  catch
    :exit, reason -> {:error, %{index: index, reason: format_reason(reason)}}
    :throw, value -> {:error, %{index: index, reason: format_reason(value)}}
  end

  defp finish_feed(%{products: [], errors: errors}),
    do: {:error, {:all_products_failed, Enum.reverse(errors)}}

  defp finish_feed(%{products: products, errors: errors}) do
    {:ok,
     %{
       products: Enum.reverse(products),
       skipped: length(errors),
       errors: Enum.reverse(errors)
     }}
  end

  defp format_reason(reason) when is_binary(reason), do: reason
  defp format_reason(reason), do: inspect(reason)

  defp strip_default_namespace(xml) do
    Regex.replace(@onix_xmlns_re, xml, "")
  end

  @doc """
  Derive a document id from a parsed product map. Prefers the
  `_publishedId` field (set by `parse/1` from `<RecordReference>`),
  falls back to the first `productIdentifiers[].idValue`, and finally to a
  DETERMINISTIC `imported-<hash>` derived from the record's own content.

  The fallback used to be a random `imported-<n>` placeholder. A random id
  is a data-integrity bug in an import pipeline: a record with no
  `<RecordReference>` and no `<ProductIdentifier>` drew a fresh id on every
  re-sync, so it could never dedupe through the upsert path and instead
  accumulated one duplicate draft per import run. `imported-<hash>` maps the
  same record to the same id every time, which is what the upsert path needs.
  """
  @spec doc_id_for(map()) :: String.t()
  def doc_id_for(product) when is_map(product) do
    published_id = Map.get(product, "_publishedId")

    cond do
      is_binary(published_id) and String.trim(published_id) != "" ->
        published_id

      true ->
        case Map.get(product, "productIdentifiers", []) do
          [%{"idValue" => value} | _] when is_binary(value) and value != "" ->
            value

          _ ->
            "imported-#{fallback_hash(product)}"
        end
    end
  end

  # ── Deterministic fallback id ───────────────────────────────────────────
  #
  # Identity key, in order of preference:
  #
  #   1. The NARROW key — title + first contributor name + productForm.
  #      These three are the record's bibliographic identity: an ONIX
  #      record that keeps describing the same book keeps the same title,
  #      the same lead contributor and the same product form across
  #      re-syncs, while descriptive fields (blurbs, prices, availability,
  #      supply detail) churn constantly. Keying on the narrow set is what
  #      makes a re-sync a NO-OP rather than a duplicate — hashing the whole
  #      record would re-duplicate on every price change, i.e. it would
  #      re-introduce the very bug this replaces, only less often.
  #
  #   2. If all three are empty, the record carries no bibliographic
  #      identity at all, so we fall back to a canonical encoding of the
  #      WHOLE product map. That is still deterministic (same bytes in →
  #      same id out) and it keeps two genuinely different content-free
  #      records from colliding onto one id.
  #
  # Two id-less records that agree on title AND contributor AND product form
  # collide by design: with no `<RecordReference>` and no
  # `<ProductIdentifier>`, that is the same book as far as ONIX can say.
  defp fallback_hash(product) do
    key =
      case narrow_identity(product) do
        [] -> ["whole:", canonical_iodata(product)]
        parts -> parts
      end

    :sha256
    |> :crypto.hash(IO.iodata_to_binary(key))
    |> Base.encode16(case: :lower)
    |> binary_part(0, 16)
  end

  defp narrow_identity(product) do
    parts = [
      ["title:", to_string(title_for(product) || "")],
      ["contributor:", first_contributor_name(product)],
      ["productForm:", to_string(Map.get(product, "productForm") || "")]
    ]

    if Enum.all?(parts, fn [_label, value] -> value == "" end), do: [], else: parts
  end

  defp first_contributor_name(product) do
    with [contributor | _] <- Map.get(product, "contributors", []),
         %{} = person <- Map.get(contributor, "personName") do
      Map.get(person, "personNameInverted") || Map.get(person, "personName") || ""
    else
      _ ->
        case Map.get(product, "contributors", []) do
          [%{"corporateName" => %{} = corp} | _] ->
            Map.get(corp, "corporateNameInverted") || Map.get(corp, "corporateName") || ""

          _ ->
            ""
        end
    end
  end

  # Order-independent, type-tagged encoding. Elixir map iteration order is an
  # implementation detail, so keys are sorted before encoding; the type tags
  # (`m`/`l`/`s`) keep a map from hashing the same as a list that happens to
  # flatten to the same bytes.
  defp canonical_iodata(%{} = map) do
    inner =
      map
      |> Enum.sort_by(fn {k, _v} -> to_string(k) end)
      |> Enum.map(fn {k, v} -> [to_string(k), "=", canonical_iodata(v), ";"] end)

    ["m(", inner, ")"]
  end

  defp canonical_iodata(list) when is_list(list) do
    ["l(", Enum.map(list, &[canonical_iodata(&1), ";"]), ")"]
  end

  defp canonical_iodata(value) when is_binary(value), do: ["s(", value, ")"]
  defp canonical_iodata(value), do: ["s(", inspect(value), ")"]

  @doc """
  Best-effort title extraction. Walks `titleDetails[0].titleElements[0].titleText`.
  Returns `nil` when no title is present.
  """
  @spec title_for(map()) :: String.t() | nil
  def title_for(product) when is_map(product) do
    with [td | _] <- Map.get(product, "titleDetails", []),
         elements when is_list(elements) <- Map.get(td, "titleElements", []),
         [te | _] <- elements,
         text when is_binary(text) <- Map.get(te, "titleText") do
      text
    else
      _ -> nil
    end
  end

  # ────────────────────────────────────────────────────────────────────────
  # Per-product walk
  # ────────────────────────────────────────────────────────────────────────

  defp parse_product(product_node) do
    %{}
    |> put_record_reference(product_node)
    |> put_scalar(product_node, "NotificationType", "notificationType")
    |> put_scalar(product_node, "DeletionText", "deletionText")
    |> put_scalar(product_node, "RecordSourceType", "recordSourceType")
    |> put_scalar(product_node, "RecordSourceName", "recordSourceName")
    |> put_product_identifiers(product_node)
    |> put_descriptive_detail(product_node)
    |> put_collateral_detail(product_node)
    |> put_publishing_detail(product_node)
    |> put_related_material(product_node)
    |> put_product_supplies(product_node)
    |> prune_empties()
  end

  # ── RecordReference → _publishedId (strip host:) ────────────────────────

  defp put_record_reference(acc, node) do
    case text_at(node, ~x"./RecordReference/text()"s) do
      "" ->
        acc

      raw ->
        Map.put(acc, "_publishedId", strip_host_prefix(raw))
    end
  end

  defp strip_host_prefix(value) when is_binary(value) do
    case String.split(value, ":", parts: 2) do
      [_host, rest] -> rest
      [only] -> only
    end
  end

  # ── ProductIdentifiers ──────────────────────────────────────────────────

  defp put_product_identifiers(acc, node) do
    ids =
      node
      |> xpath(~x"./ProductIdentifier"l)
      |> Enum.map(&parse_product_identifier/1)
      |> Enum.reject(&(&1 == %{}))

    if ids == [], do: acc, else: Map.put(acc, "productIdentifiers", ids)
  end

  defp parse_product_identifier(node) do
    %{}
    |> put_scalar(node, "ProductIDType", "productIdType")
    |> put_scalar(node, "IDTypeName", "idTypeName")
    |> put_scalar(node, "IDValue", "idValue")
  end

  # ── DescriptiveDetail (flattened to top-level book fields) ──────────────

  defp put_descriptive_detail(acc, product_node) do
    case xpath(product_node, ~x"./DescriptiveDetail"o) do
      nil ->
        acc

      dd ->
        acc
        |> put_scalar(dd, "ProductForm", "productForm")
        |> put_product_form_detail(dd)
        |> put_composites(
          xpath(dd, ~x"./ProductFormFeature"l),
          "productFormFeatures",
          @product_form_feature_children
        )
        |> put_epub_technical_protection(dd)
        |> put_epub_usage_constraints(dd)
        |> put_title_details(dd)
        |> put_contributors(dd)
        |> put_composites(xpath(dd, ~x"./Language"l), "languages", @language_children)
        |> put_composites(xpath(dd, ~x"./Extent"l), "extents", @extent_children)
        |> put_subjects(dd)
    end
  end

  defp put_product_form_detail(acc, dd_node) do
    case xpath(dd_node, ~x"./ProductFormDetail/text()"ls) do
      [] -> acc
      [one] -> Map.put(acc, "productFormDetail", one)
      many -> Map.put(acc, "productFormDetail", many)
    end
  end

  # One code, as book.json declares it; several stay a list so none is lost.
  defp put_epub_technical_protection(acc, dd_node) do
    case xpath(dd_node, ~x"./EpubTechnicalProtection/text()"ls) do
      [] -> acc
      [one] -> Map.put(acc, "epubTechnicalProtection", one)
      many -> Map.put(acc, "epubTechnicalProtection", many)
    end
  end

  # `<EpubUsageLimit>` becomes the `epubUsageLimit` composite; several stay a list.
  defp put_epub_usage_constraints(acc, dd_node) do
    constraints =
      dd_node
      |> xpath(~x"./EpubUsageConstraint"l)
      |> Enum.map(fn node ->
        limits =
          node
          |> xpath(~x"./EpubUsageLimit"l)
          |> Enum.map(fn limit ->
            %{}
            |> put_scalar(limit, "Quantity", "quantity")
            |> put_scalar(limit, "EpubUsageUnit", "epubUsageUnit")
          end)
          |> Enum.reject(&empty_map?/1)

        %{}
        |> put_scalar(node, "EpubUsageType", "epubUsageType")
        |> put_scalar(node, "EpubUsageStatus", "epubUsageStatus")
        |> maybe_put(
          "epubUsageLimit",
          case limits do
            [] -> nil
            [one] -> one
            many -> many
          end
        )
      end)
      |> Enum.reject(&empty_map?/1)

    if constraints == [], do: acc, else: Map.put(acc, "epubUsageConstraints", constraints)
  end

  defp put_title_details(acc, dd_node) do
    details =
      dd_node
      |> xpath(~x"./TitleDetail"l)
      |> Enum.map(&parse_title_detail/1)
      |> Enum.reject(&empty_map?/1)

    if details == [], do: acc, else: Map.put(acc, "titleDetails", details)
  end

  defp parse_title_detail(node) do
    elements =
      node
      |> xpath(~x"./TitleElement"l)
      |> Enum.map(&parse_title_element/1)
      |> Enum.reject(&empty_map?/1)

    %{}
    |> put_scalar(node, "TitleType", "titleType")
    |> maybe_put("titleElements", if(elements == [], do: nil, else: elements))
  end

  defp parse_title_element(node) do
    %{}
    |> put_scalar(node, "TitleElementLevel", "titleElementLevel")
    |> put_scalar(node, "TitleText", "titleText")
    |> put_prefixed_title(node)
    |> put_scalar(node, "Subtitle", "subtitle")
  end

  # ONIX 3.0 may split a title into <TitlePrefix> (or <NoPrefix/>) plus
  # <TitleWithoutPrefix> instead of <TitleText>. Join them so the book
  # still has a titleText: "The" + "Hobbit" → "The Hobbit".
  defp put_prefixed_title(%{"titleText" => _} = acc, _node), do: acc

  defp put_prefixed_title(acc, node) do
    case text_at(node, build_text_xpath("TitleWithoutPrefix")) do
      "" ->
        acc

      rest ->
        case text_at(node, build_text_xpath("TitlePrefix")) do
          "" -> Map.put(acc, "titleText", rest)
          prefix -> Map.put(acc, "titleText", prefix <> " " <> rest)
        end
    end
  end

  defp put_contributors(acc, dd_node) do
    contributors =
      dd_node
      |> xpath(~x"./Contributor"l)
      |> Enum.map(&parse_contributor/1)
      |> Enum.reject(&empty_map?/1)

    if contributors == [], do: acc, else: Map.put(acc, "contributors", contributors)
  end

  defp parse_contributor(node) do
    person_name =
      %{}
      |> put_scalar(node, "PersonName", "personName")
      |> put_scalar(node, "PersonNameInverted", "personNameInverted")
      |> put_scalar(node, "TitlesBeforeNames", "titlesBeforeNames")
      |> put_scalar(node, "NamesBeforeKey", "namesBeforeKey")
      |> put_scalar(node, "PrefixToKey", "prefixToKey")
      |> put_scalar(node, "KeyNames", "keyNames")
      |> put_scalar(node, "NamesAfterKey", "namesAfterKey")
      |> put_scalar(node, "SuffixToKey", "suffixToKey")
      |> put_scalar(node, "LettersAfterNames", "lettersAfterNames")
      |> put_scalar(node, "TitlesAfterNames", "titlesAfterNames")

    corporate_name =
      %{}
      |> put_scalar(node, "CorporateName", "corporateName")
      |> put_scalar(node, "CorporateNameInverted", "corporateNameInverted")

    %{}
    |> put_scalar(node, "SequenceNumber", "sequenceNumber")
    |> put_scalar(node, "ContributorRole", "contributorRole")
    |> put_scalar(node, "NameType", "nameType")
    |> maybe_put("nameIdentifiers", name_identifiers(node))
    |> maybe_put("personName", if(empty_map?(person_name), do: nil, else: person_name))
    |> maybe_put("corporateName", if(empty_map?(corporate_name), do: nil, else: corporate_name))
  end

  defp name_identifiers(node) do
    node
    |> xpath(~x"./NameIdentifier"l)
    |> Enum.map(fn id ->
      %{}
      |> put_scalar(id, "NameIDType", "nameIdType")
      |> put_scalar(id, "IDTypeName", "idTypeName")
      |> put_scalar(id, "IDValue", "idValue")
    end)
    |> Enum.reject(&empty_map?/1)
    |> case do
      [] -> nil
      ids -> ids
    end
  end

  # `<Language>` / `<Extent>`: each child element becomes its camelCase key
  # (`LanguageRole` → `languageRole`), the shape book.json declares.
  defp put_composites(acc, nodes, field, children) do
    entries =
      nodes
      |> Enum.map(fn node ->
        Enum.reduce(children, %{}, fn name, m ->
          {first, rest} = String.split_at(name, 1)
          put_scalar(m, node, name, String.downcase(first) <> rest)
        end)
      end)
      |> Enum.reject(&empty_map?/1)

    if entries == [], do: acc, else: Map.put(acc, field, entries)
  end

  # The exporter splits subjects into two top-level book fields:
  #   • `themaSubjectCategory` — array of Thema codes from `<Subject>` whose
  #     `<SubjectSchemeIdentifier>` is `93`. The MainSubject (the one with
  #     `<MainSubject/>` child) is hoisted to the head of the array — Boss
  #     Q3 convention.
  #   • `subjects` — everything else, with the composite shape preserved.
  defp put_subjects(acc, dd_node) do
    subjects =
      dd_node
      |> xpath(~x"./Subject"l)
      |> Enum.map(&parse_subject_node/1)

    {thema, other} =
      Enum.split_with(subjects, fn s ->
        Map.get(s, "subjectSchemeIdentifier") == "93" and
          is_binary(Map.get(s, "subjectCode")) and
          Map.get(s, "subjectCode") != ""
      end)

    thema_codes =
      thema
      |> hoist_main_subject_first()
      |> Enum.map(&Map.get(&1, "subjectCode"))

    other_compact = Enum.reject(other, &empty_map?/1)

    acc
    |> maybe_put("themaSubjectCategory", if(thema_codes == [], do: nil, else: thema_codes))
    |> maybe_put("subjects", if(other_compact == [], do: nil, else: other_compact))
  end

  defp hoist_main_subject_first(thema) do
    {mains, rest} = Enum.split_with(thema, &(Map.get(&1, "mainSubject") == true))
    mains ++ rest
  end

  defp parse_subject_node(node) do
    main =
      case xpath(node, ~x"./MainSubject"o) do
        nil -> false
        _ -> true
      end

    %{}
    |> maybe_put("mainSubject", if(main, do: true, else: nil))
    |> put_scalar(node, "SubjectSchemeIdentifier", "subjectSchemeIdentifier")
    |> put_scalar(node, "SubjectSchemeName", "subjectSchemeName")
    |> put_scalar(node, "SubjectSchemeVersion", "subjectSchemeVersion")
    |> put_scalar(node, "SubjectCode", "subjectCode")
    |> put_scalar(node, "SubjectHeadingText", "subjectHeadingText")
  end

  # ── CollateralDetail ────────────────────────────────────────────────────

  defp put_collateral_detail(acc, product_node) do
    case xpath(product_node, ~x"./CollateralDetail"o) do
      nil ->
        acc

      cd ->
        text_contents =
          cd
          |> xpath(~x"./TextContent"l)
          |> Enum.map(&parse_text_content/1)
          |> Enum.reject(&empty_map?/1)

        cited_contents =
          cd
          |> xpath(~x"./CitedContent"l)
          |> Enum.map(&parse_cited_content/1)
          |> Enum.reject(&empty_map?/1)

        supporting_resources =
          cd
          |> xpath(~x"./SupportingResource"l)
          |> Enum.map(&parse_supporting_resource/1)
          |> Enum.reject(&empty_map?/1)

        prizes =
          cd
          |> xpath(~x"./Prize"l)
          |> Enum.map(&parse_prize/1)
          |> Enum.reject(&empty_map?/1)

        block =
          %{}
          |> maybe_put("textContents", if(text_contents == [], do: nil, else: text_contents))
          |> maybe_put("citedContents", if(cited_contents == [], do: nil, else: cited_contents))
          |> maybe_put(
            "supportingResources",
            if(supporting_resources == [], do: nil, else: supporting_resources)
          )
          |> maybe_put("prizes", if(prizes == [], do: nil, else: prizes))

        if empty_map?(block), do: acc, else: Map.put(acc, "collateralDetail", block)
    end
  end

  defp parse_text_content(node) do
    text_map = text_map(node)

    %{}
    |> put_scalar(node, "TextType", "textType")
    |> put_scalar(node, "ContentAudience", "contentAudience")
    |> maybe_put("text", text_map)
    |> put_scalar(node, "TextAuthor", "textAuthor")
    |> put_scalar(node, "TextSourceCorporate", "textSourceCorporate")
    # ONIX 2.1 `TextSourceTitle` from older feeds; ONIX 3.0 `SourceTitle` wins when both are sent.
    |> put_scalar(node, "TextSourceTitle", "textSourceTitle")
    |> put_scalar(node, "SourceTitle", "textSourceTitle")
  end

  # ONIX 3.0 repeats `<Text language="..">` once per language, so every
  # `<Text>` becomes one key of the map. A `<Text>` with no language goes
  # under "first-non-empty"; the first text sent for a key wins.
  defp text_map(node) do
    map =
      node
      |> xpath(~x"./Text"l)
      |> Enum.reduce(%{}, fn text_el, acc ->
        case {text_string(text_el), text_at(text_el, ~x"./@language"s)} do
          {"", _lang} -> acc
          {value, ""} -> Map.put_new(acc, "first-non-empty", value)
          {value, lang} -> Map.put_new(acc, lang, value)
        end
      end)

    if map == %{}, do: nil, else: map
  end

  # The whole string value of one `<Text>`, not only its first text node, so an
  # XHTML text (`<p>One.</p><p>Two.</p>`) or inline markup (`<em>`) keeps
  # every word. Plain text comes back byte for byte; markup collapses
  # whitespace and puts each block element on its own line.
  defp text_string(text_el) do
    content = xml_element(text_el, :content)

    if Enum.any?(content, fn child -> Record.is_record(child, :xmlElement) end) do
      markup_text(content)
    else
      content |> Enum.map(&markup_segment/1) |> IO.iodata_to_binary()
    end
  end

  defp markup_text(content) do
    content
    |> Enum.map(&markup_segment/1)
    |> IO.iodata_to_binary()
    |> String.split(@text_break)
    |> Enum.map(&(&1 |> String.replace(~r/\s+/u, " ") |> String.trim()))
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n")
  end

  defp markup_segment(xml_text(value: value)), do: to_string(value)

  defp markup_segment(xml_element(name: name, content: content)) do
    inner = Enum.map(content, &markup_segment/1)
    if text_block_tag?(name), do: [@text_break, inner, @text_break], else: inner
  end

  defp markup_segment(_other), do: []

  defp text_block_tag?(name) do
    local = name |> Atom.to_string() |> String.split(":") |> List.last() |> String.downcase()
    local in @text_block_tags
  end

  defp parse_supporting_resource(node) do
    versions =
      node
      |> xpath(~x"./ResourceVersion"l)
      |> Enum.map(&parse_resource_version/1)
      |> Enum.reject(&empty_map?/1)

    %{}
    |> put_scalar(node, "ResourceContentType", "resourceContentType")
    |> put_scalar(node, "ContentAudience", "contentAudience")
    |> put_scalar(node, "ResourceMode", "resourceMode")
    |> maybe_put("resourceVersions", if(versions == [], do: nil, else: versions))
  end

  defp parse_cited_content(node) do
    cited_date =
      case xpath(node, ~x"./ContentDate"o) do
        nil ->
          nil

        date_node ->
          %{}
          |> put_scalar(date_node, "ContentDateRole", "contentDateRole")
          |> maybe_put("date", presence(compact_to_iso(text_at(date_node, ~x"./Date/text()"s))))
      end

    %{}
    |> put_scalar(node, "CitedContentType", "citedContentType")
    |> put_scalar(node, "ContentAudience", "contentAudience")
    |> put_scalar(node, "SourceType", "sourceType")
    |> put_scalar(node, "SourceTitle", "sourceTitle")
    |> put_scalar(node, "ResourceLink", "resourceLink")
    |> maybe_put("citedDate", if(empty_map?(cited_date), do: nil, else: cited_date))
  end

  defp parse_prize(node) do
    %{}
    |> put_scalar(node, "PrizeName", "prizeName")
    |> put_scalar(node, "PrizeYear", "prizeYear")
    |> put_scalar(node, "PrizeCountry", "prizeCountry")
    |> put_scalar(node, "PrizeCode", "prizeCode")
    |> put_scalar(node, "PrizeStatement", "prizeStatement")
    |> put_scalar(node, "PrizeJury", "prizeJury")
  end

  defp parse_resource_version(node) do
    features =
      node
      |> xpath(~x"./ResourceVersionFeature"l)
      |> Enum.map(fn feature_node ->
        %{}
        |> put_scalar(feature_node, "ResourceVersionFeatureType", "resourceVersionFeatureType")
        |> put_scalar(feature_node, "FeatureValue", "featureValue")
      end)
      |> Enum.reject(&empty_map?/1)

    # The book keeps one `contentDate`; the first `<ContentDate>` wins.
    content_date =
      node
      |> parse_dates(~x"./ContentDate"l, "ContentDateRole", "contentDateRole")
      |> List.first()

    %{}
    |> put_scalar(node, "ResourceForm", "resourceForm")
    |> maybe_put("resourceVersionFeatures", if(features == [], do: nil, else: features))
    |> put_scalar(node, "ResourceLink", "resourceLink")
    |> maybe_put("contentDate", content_date)
  end

  # ── PublishingDetail ────────────────────────────────────────────────────

  defp put_publishing_detail(acc, product_node) do
    case xpath(product_node, ~x"./PublishingDetail"o) do
      nil ->
        acc

      pd ->
        imprint = parse_imprint(xpath(pd, ~x"./Imprint"o))

        publishers =
          pd
          |> xpath(~x"./Publisher"l)
          |> Enum.map(&parse_publisher/1)
          |> Enum.reject(&empty_map?/1)

        publishing_dates =
          pd
          |> xpath(~x"./PublishingDate"l)
          |> Enum.map(&parse_publishing_date/1)
          |> Enum.reject(&empty_map?/1)

        block =
          %{}
          |> maybe_put("imprint", if(empty_map?(imprint), do: nil, else: imprint))
          |> maybe_put("publishers", if(publishers == [], do: nil, else: publishers))
          |> put_scalar(pd, "CityOfPublication", "cityOfPublication")
          |> put_scalar(pd, "CountryOfPublication", "countryOfPublication")
          |> put_scalar(pd, "PublishingStatus", "publishingStatus")
          |> put_scalar(pd, "PublishingStatusNote", "publishingStatusNote")
          |> maybe_put(
            "publishingDates",
            if(publishing_dates == [], do: nil, else: publishing_dates)
          )
          |> put_scalar(pd, "LatestReprintNumber", "latestReprintNumber")
          |> maybe_put(
            "copyrightStatement",
            parse_copyright_statement(xpath(pd, ~x"./CopyrightStatement"o))
          )

        if empty_map?(block), do: acc, else: Map.put(acc, "publishingDetail", block)
    end
  end

  defp parse_imprint(nil), do: %{}

  defp parse_imprint(node) do
    identifier =
      case xpath(node, ~x"./ImprintIdentifier"o) do
        nil ->
          nil

        id_node ->
          id =
            %{}
            |> put_scalar(id_node, "ImprintIDType", "imprintIDType")
            |> put_scalar(id_node, "IDValue", "idValue")

          if empty_map?(id), do: nil, else: id
      end

    %{}
    |> maybe_put("imprintIdentifier", identifier)
    |> put_scalar(node, "ImprintName", "imprintName")
  end

  defp parse_publisher(node) do
    identifier =
      case xpath(node, ~x"./PublisherIdentifier"o) do
        nil ->
          nil

        id_node ->
          id =
            %{}
            |> put_scalar(id_node, "PublisherIDType", "publisherIDType")
            |> put_scalar(id_node, "IDValue", "idValue")

          if empty_map?(id), do: nil, else: id
      end

    %{}
    |> put_scalar(node, "PublishingRole", "publishingRole")
    |> maybe_put("publisherIdentifier", identifier)
    |> put_scalar(node, "PublisherName", "publisherName")
  end

  # The book schema holds one statement; the first one is read.
  defp parse_copyright_statement(nil), do: nil

  defp parse_copyright_statement(node) do
    owners =
      node
      |> xpath(~x"./CopyrightOwner"l)
      |> Enum.map(&parse_copyright_owner/1)
      |> Enum.reject(&empty_map?/1)

    statement =
      %{}
      |> put_scalar(node, "CopyrightYear", "copyrightYear")
      |> maybe_put("copyrightOwners", if(owners == [], do: nil, else: owners))

    if empty_map?(statement), do: nil, else: statement
  end

  defp parse_copyright_owner(node) do
    identifier =
      case xpath(node, ~x"./CopyrightOwnerIdentifier"o) do
        nil ->
          nil

        id_node ->
          id =
            %{}
            |> put_scalar(id_node, "CopyrightOwnerIDType", "copyrightOwnerIDType")
            |> put_scalar(id_node, "IDValue", "idValue")

          if empty_map?(id), do: nil, else: id
      end

    %{}
    |> maybe_put("copyrightOwnerIdentifier", identifier)
    |> put_scalar(node, "PersonName", "personName")
    |> put_scalar(node, "CorporateName", "corporateName")
  end

  # ONIX `<Date>` is compact `YYYYMMDD`. The exporter accepts ISO-8601
  # (`YYYY-MM-DD`) and strips dashes on the way out. To round-trip
  # byte-stably, the importer rehydrates compact → ISO so the exporter
  # produces the same compact form. (A book.json `date` of `"20260429"`
  # would also round-trip, but `"2026-04-29"` is the canonical form
  # in book.json fixtures.)
  defp parse_publishing_date(node) do
    role = text_at(node, ~x"./PublishingDateRole/text()"s)
    raw_date = text_at(node, ~x"./Date/text()"s)
    iso_date = compact_to_iso(raw_date)

    %{}
    |> maybe_put("publishingDateRole", presence(role))
    |> maybe_put("date", presence(iso_date))
  end

  defp compact_to_iso(""), do: ""

  defp compact_to_iso(<<y::binary-size(4), m::binary-size(2), d::binary-size(2)>>) do
    "#{y}-#{m}-#{d}"
  end

  defp compact_to_iso(other), do: other

  # ── RelatedMaterial (RelatedWork*, RelatedProduct*) ─────────────────────

  defp put_related_material(acc, product_node) do
    case xpath(product_node, ~x"./RelatedMaterial"o) do
      nil ->
        acc

      rm ->
        works =
          rm
          |> xpath(~x"./RelatedWork"l)
          |> Enum.map(&parse_related_work/1)
          |> Enum.reject(&empty_map?/1)

        products =
          rm
          |> xpath(~x"./RelatedProduct"l)
          |> Enum.map(&parse_related_product/1)
          |> Enum.reject(&empty_map?/1)

        block =
          %{}
          |> maybe_put("relatedWorks", if(works == [], do: nil, else: works))
          |> maybe_put("relatedProducts", if(products == [], do: nil, else: products))

        if empty_map?(block), do: acc, else: Map.put(acc, "relatedMaterial", block)
    end
  end

  defp parse_related_work(node) do
    id =
      case xpath(node, ~x"./WorkIdentifier"o) do
        nil ->
          %{}

        id_node ->
          %{}
          |> put_scalar(id_node, "WorkIDType", "workIDType")
          |> put_scalar(id_node, "IDValue", "idValue")
      end

    %{}
    |> put_scalar(node, "WorkRelationCode", "workRelationCode")
    |> maybe_put("workIdentifier", if(empty_map?(id), do: nil, else: id))
  end

  defp parse_related_product(node) do
    id =
      case xpath(node, ~x"./ProductIdentifier"o) do
        nil ->
          %{}

        id_node ->
          %{}
          |> put_scalar(id_node, "ProductIDType", "productIDType")
          |> put_scalar(id_node, "IDValue", "idValue")
      end

    %{}
    |> put_scalar(node, "ProductRelationCode", "productRelationCode")
    |> maybe_put("productIdentifier", if(empty_map?(id), do: nil, else: id))
    |> put_scalar(node, "ProductForm", "productForm")
  end

  # ── ProductSupply ───────────────────────────────────────────────────────

  defp put_product_supplies(acc, product_node) do
    supplies =
      product_node
      |> xpath(~x"./ProductSupply"l)
      |> Enum.map(&parse_product_supply/1)
      |> Enum.reject(&empty_map?/1)

    if supplies == [], do: acc, else: Map.put(acc, "productSupplies", supplies)
  end

  defp parse_product_supply(node) do
    market = parse_market(xpath(node, ~x"./Market"o))
    market_pub = parse_market_publishing(xpath(node, ~x"./MarketPublishingDetail"o))

    supply_details =
      node
      |> xpath(~x"./SupplyDetail"l)
      |> Enum.map(&parse_supply_detail/1)
      |> Enum.reject(&empty_map?/1)

    %{}
    |> maybe_put("market", if(empty_map?(market), do: nil, else: market))
    |> maybe_put(
      "marketPublishingDetail",
      if(empty_map?(market_pub), do: nil, else: market_pub)
    )
    |> maybe_put(
      "supplyDetails",
      if(supply_details == [], do: nil, else: supply_details)
    )
  end

  defp parse_market(nil), do: %{}

  defp parse_market(node) do
    territory = parse_territory(xpath(node, ~x"./Territory"o))
    maybe_put(%{}, "territory", if(empty_map?(territory), do: nil, else: territory))
  end

  defp parse_territory(nil), do: %{}

  defp parse_territory(node) do
    countries =
      case text_at(node, ~x"./CountriesIncluded/text()"s) do
        "" -> []
        joined -> String.split(joined, ~r/\s+/, trim: true)
      end

    maybe_put(%{}, "countries", if(countries == [], do: nil, else: countries))
  end

  defp parse_market_publishing(nil), do: %{}

  defp parse_market_publishing(node) do
    reps =
      node
      |> xpath(~x"./PublisherRepresentative"l)
      |> Enum.map(&parse_publisher_representative/1)
      |> Enum.reject(&empty_map?/1)

    dates = parse_dates(node, ~x"./MarketDate"l, "MarketDateRole", "marketDateRole")

    %{}
    |> maybe_put("publisherRepresentatives", if(reps == [], do: nil, else: reps))
    |> put_scalar(node, "MarketPublishingStatus", "marketPublishingStatus")
    |> maybe_put("marketDates", if(dates == [], do: nil, else: dates))
  end

  # `<MarketDate>` / `<SupplyDate>`: the role plus a compact `<Date>`,
  # rehydrated to ISO like `<PublishingDate>` so export writes it back as is.
  defp parse_dates(node, path, role_name, role_field) do
    node
    |> xpath(path)
    |> Enum.map(fn date_node ->
      %{}
      |> put_scalar(date_node, role_name, role_field)
      |> maybe_put("date", presence(compact_to_iso(text_at(date_node, ~x"./Date/text()"s))))
    end)
    |> Enum.reject(&empty_map?/1)
  end

  defp parse_publisher_representative(node) do
    %{}
    |> put_scalar(node, "AgentRole", "agentRole")
    |> put_scalar(node, "AgentName", "agentName")
  end

  defp parse_supply_detail(node) do
    supplier =
      case xpath(node, ~x"./Supplier"o) do
        nil -> %{}
        s -> parse_supplier(s)
      end

    prices =
      node
      |> xpath(~x"./Price"l)
      |> Enum.map(&parse_price/1)
      |> Enum.reject(&empty_map?/1)

    dates = parse_dates(node, ~x"./SupplyDate"l, "SupplyDateRole", "supplyDateRole")

    %{}
    |> maybe_put("supplier", if(empty_map?(supplier), do: nil, else: supplier))
    |> put_scalar(node, "ProductAvailability", "productAvailability")
    |> maybe_put("supplyDates", if(dates == [], do: nil, else: dates))
    |> maybe_put("prices", if(prices == [], do: nil, else: prices))
    |> put_scalar(node, "UnpricedItemType", "unpricedItemType")
  end

  # The book schema holds one `supplierIdentifier`; the first one is kept.
  defp parse_supplier(node) do
    identifier =
      case xpath(node, ~x"./SupplierIdentifier"o) do
        nil ->
          nil

        id ->
          %{}
          |> put_scalar(id, "SupplierIDType", "supplierIDType")
          |> put_scalar(id, "IDValue", "idValue")
      end

    %{}
    |> put_scalar(node, "SupplierRole", "supplierRole")
    |> maybe_put("supplierIdentifier", if(empty_map?(identifier), do: nil, else: identifier))
    |> put_scalar(node, "SupplierName", "supplierName")
  end

  defp parse_price(node) do
    %{}
    |> put_scalar(node, "PriceType", "priceType")
    |> put_scalar(node, "PriceAmount", "priceAmount")
    |> put_scalar(node, "CurrencyCode", "currencyCode")
  end

  # ────────────────────────────────────────────────────────────────────────
  # Generic helpers
  # ────────────────────────────────────────────────────────────────────────

  # Pull the text content of a single child element (by ONIX local name)
  # and stamp it into the accumulator under `field` if present. Uses a
  # manually-built `%SweetXpath{}` because the `~x` sigil is a compile-time
  # macro and cannot interpolate the element name at runtime.
  defp put_scalar(acc, node, onix_name, field) do
    case text_at(node, build_text_xpath(onix_name)) do
      "" -> acc
      value -> Map.put(acc, field, value)
    end
  end

  defp build_text_xpath(local_name) when is_binary(local_name) do
    %SweetXpath{
      path: ~c"./" ++ String.to_charlist(local_name) ++ ~c"/text()",
      is_value: true,
      is_list: false,
      is_keyword: false,
      is_optional: false,
      cast_to: :string,
      namespaces: []
    }
  end

  defp text_at(node, xpath_spec) do
    case xpath(node, xpath_spec) do
      nil -> ""
      value when is_binary(value) -> value
      value -> to_string(value)
    end
  end

  defp maybe_put(acc, _key, nil), do: acc
  defp maybe_put(acc, _key, ""), do: acc
  defp maybe_put(acc, key, value), do: Map.put(acc, key, value)

  defp empty_map?(%{} = m), do: map_size(m) == 0
  defp empty_map?(_), do: false

  defp presence(""), do: nil
  defp presence(value), do: value

  # Drop top-level keys whose values came out empty after walking
  # (sub-blocks already handle their own emptiness).
  defp prune_empties(map) do
    Enum.reduce(map, %{}, fn
      {_k, ""}, acc -> acc
      {_k, nil}, acc -> acc
      {_k, []}, acc -> acc
      {k, v}, acc -> Map.put(acc, k, v)
    end)
  end
end
