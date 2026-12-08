defmodule Barkpark.Content.Writer do
  @moduledoc """
  The document WRITE concern (E) — create / clone / upsert plus the write-path
  helpers: envelope coercion, id/rev generation, plugin pre-write transforms, schema
  initial-values + Expectation scaffolding, deep-merge, and dynamic-token
  resolution.

  Extracted from `Barkpark.Content` (decomposition Step 13, concern E).
  `Barkpark.Content` keeps facade delegations so every external caller is
  unchanged; reads (`get_document`/`get_schema`), the lifecycle hub, and the
  edges/sheets collaborators are called back through `Barkpark.Content.*` /
  their own modules.
  """

  import Ecto.Query, only: [from: 2]

  alias Barkpark.Repo
  alias Barkpark.Content

  alias Barkpark.Content.{
    Broadcast,
    Document,
    DraftId,
    Encryption,
    LabelSpine,
    Labels,
    SchemaDefinition,
    Scope,
    Sheets,
    TitleDerivation,
    Today,
    Warnings,
    WriteScope
  }

  alias Barkpark.Tasks.Criteria

  alias Barkpark.Content.Papers.BlockOps
  alias Barkpark.ManagedRuntime.WriteAdmission.Door
  alias Barkpark.Content.{FixedDocuments, InsertOnly, PreWriteFences, PreWriteTransforms}
  alias Barkpark.Content.LinkHrefFence

  alias Barkpark.PortableDoc.{FieldVocabulary, HtmlSanitizer, Projection, Render, Synthesis}

  require Logger

  @doc """
  Run the registered pre-write `:check` steps over `attrs` and answer `:ok`
  or the first refusal, verbatim.

  Kept for callers of the old name: the task kind check that used to live
  here is now the Tasks plugin's `Validation.validate_task_kind/2`, declared by
  that plugin as a `pre_write_transforms/0` `:check` and run by the two
  write doors through `Barkpark.Content.PreWriteTransforms` (task-aed4f02e57d3a760).
  With plugins off nothing is registered and every write answers `:ok`.
  """
  @spec validate_task_kind(String.t(), map()) :: :ok | term()
  def validate_task_kind(type, attrs) do
    case PreWriteTransforms.run(PreWriteTransforms.list(), type, attrs) do
      {:ok, _attrs} -> :ok
      refusal -> refusal
    end
  end

  @doc """
  Validate document content against its schema. Returns {:ok, content} or
  {:error, errors_map}.

  `opts` may carry the write's `workspace_id` / `project_id`: the schema is
  then read IN THAT SCOPE, which is what inlines a workspace-owned named
  object type (E3.6 `kind: "object"`) into the composite whose subfield rules
  the walker checks. An unscoped read never inlines a tenant's object type
  (the tenancy guard in `Schema.resolve_object_type/3`), so before this
  (Gyldendal parity E1.11) a `required` inside `seo` was invisible to the
  write door.
  """
  def validate_document(type, title, content, dataset, opts \\ []) do
    case validate_document_findings(type, title, content, dataset, opts) do
      {:ok, content, _warning_findings} -> {:ok, content}
      {:error, errors, _findings, _warning_findings} -> {:error, errors}
    end
  end

  @doc """
  Same contract as `validate_document/5`, PLUS the `finding()` list
  (`%{path:, message:, code:, params:}`, task-1dac662bed153203) behind the
  same errors map — so a caller that wants to put `code`/`params` on the
  wire (the HTTP `validation_failed` envelope) can, without `validate_document/5`
  itself changing shape for its two other callers (`content/forms.ex`,
  the Studio doc handler), who keep reading the plain `{:error, errors}` they
  always have.

  Walks the schema TWICE (once for the legacy string-keyed `errors`, once for
  `check_findings/3`'s structured list) rather than deriving one from the
  other, so `validate_document/5`'s wire-facing `errors` map stays the exact
  bytes `Validation.validate/3` has always produced — no new grouping logic
  to get subtly wrong.
  """
  @spec validate_document_findings(
          String.t(),
          String.t() | nil,
          map() | nil,
          String.t(),
          keyword()
        ) ::
          {:ok, map() | nil, [Barkpark.Content.Validation.finding()]}
          | {:error, map(), [Barkpark.Content.Validation.finding()],
             [Barkpark.Content.Validation.finding()]}
  def validate_document_findings(type, title, content, dataset, opts \\ []) do
    scope = Keyword.take(opts, [:workspace_id, :project_id])

    case Content.get_schema(type, dataset, scope) do
      {:ok, schema} -> findings_for_schema(schema, title, content)
      _ -> {:ok, content, []}
    end
  end

  # The "a schema was found" half of `validate_document_findings/5`, pulled
  # out so `do_check_document_schema/4` (task-3c085ff3fc199ba7) can run the
  # SAME validation after its OWN `Content.get_schema` call, instead of
  # paying for a second one by calling the public function above — which
  # would ALSO hide which outcome ("schema found, content valid" vs "no
  # schema at all") produced an empty findings list, the distinction this
  # task's unknown_type advisory needs.
  defp findings_for_schema(schema, title, content) do
    # task-292d6677b94916ef — the ERROR-level `validate/3` call alone
    # decided `:ok` vs `:error` and, on `:ok`, returned immediately
    # WITHOUT ever reading `check_findings/3`'s `warnings` half — so a
    # document whose ONLY violated rule is `"level": "warning"` (an array
    # max/min, or any other rule the schema marks advisory-only) produced
    # zero findings at ALL, errors or warnings, and
    # `do_check_document_schema/4`'s `{:ok, _content} -> :ok` branch never
    # called `emit_schema_advisories/4`. `warning_findings` now rides on
    # BOTH outcomes so the caller can advise on them regardless of
    # whether the write also has an error-level problem.
    %{errors: error_findings, warnings: warning_findings} =
      Barkpark.Content.Validation.check_findings(content, title, schema)

    # task-9754deb160e95a80 — the schema's cross-field rules ride the same
    # door: error-level ones join the errors (ADVISE, or 422 on an enforcing
    # dataset), warning-level ones only ever advise.
    %{errors: cross_errors, warnings: cross_warnings} =
      Barkpark.Content.Validation.cross_findings(content, title, schema)

    # task-af038d8b0d769e82 — a deskStructure naming an icon neither Studio draws.
    warnings =
      warning_findings ++
        cross_warnings ++ Barkpark.Content.Validation.desk_icon_findings(schema, content)

    case {Barkpark.Content.Validation.validate(content, title, schema), cross_errors} do
      {{:ok, content}, []} ->
        {:ok, content, warnings}

      {{:ok, _content}, cross_errors} ->
        {:error, Barkpark.Content.FieldErrors.add_findings(%{}, cross_errors), cross_errors,
         warnings}

      {{:error, errors}, cross_errors} ->
        {:error, Barkpark.Content.FieldErrors.add_findings(errors, cross_errors),
         error_findings ++ cross_errors, warnings}
    end
  end

  @doc """
  THE MUTATE-PATH SCHEMA CHECK (task-41a740fd6701ec28) — advise by default,
  enforce per dataset.

  Until this function existed, `Barkpark.Content.Validation` was never reached
  from a write door: `validate_document/4` had exactly two callers
  (`content/forms.ex` and the Studio doc handler), neither of them a write
  funnel, so a create whose content violated its own schema's `required` rule
  answered 200 and PERSISTED.

  Mounted HERE rather than in `MutateController` on purpose (the row's
  chokepoint criterion): `create_document/4` is the funnel every create-family
  verb passes through (create / createOrReplace / createIfNotExists / replace),
  and `upsert_document/4` is the update/patch/autosave funnel. A controller
  mount would have left the Studio, plugin, CLI and forms doors unchecked.

  Two modes, per the recorded ruling — see `Barkpark.Content.Validation`'s
  moduledoc for the flag, the reasoning and the migration story:

    * `Validation.enforce?(dataset)` false (DEFAULT, every dataset) — findings
      are queued on the advisory channel (`Warnings`, charter D5) as
      `schema_validation` entries naming the field and the rule, and `:ok` is
      returned. The write lands with the SAME status and the SAME bytes it
      landed with before this function existed.
    * `Validation.enforce?(dataset)` true (per-dataset opt-in) — returns
      `{:error, {:schema_validation_failed, errors, findings}}`, which
      `Content.Errors.build/1` renders as 422 `validation_failed` with the
      per-field errors in `details` (byte-identical to before
      task-1dac662bed153203) plus a parallel `findings` list carrying
      `code`/`params` per finding. Nothing is written: this runs BEFORE the
      changeset on every branch that calls it.

  A schema with no validation rules, and content that satisfies its schema,
  both return `:ok` having queued nothing — the advisory and the refusal
  fire only on content that breaks a DECLARED rule.

  A type with NO SCHEMA AT ALL (task-3c085ff3fc199ba7 — sanity.imageAsset,
  sanity.previewUrlSecret, any Sanity-internal or just-not-yet-modeled type)
  is NOT silent either: it gets the same ADVISE/ENFORCE treatment under the
  finding code `unknown_type` (the same code `Validation`'s own richText
  block-member check already uses for an unknown block `_type`), naming the
  type and the dataset. Before this, such a write landed forever with no
  signal at all — the exact silent-acceptance gap task-41a740fd6701ec28
  closed for a DECLARED rule, left open for a type with no declaration.
  """
  @spec check_document_schema(String.t(), map(), String.t(), %Document{} | nil) ::
          :ok
          | {:error, {:document_too_large, pos_integer(), non_neg_integer()}}
          | {:error, {:schema_validation_failed, map(), [Barkpark.Content.Validation.finding()]}}
  def check_document_schema(type, attrs, dataset, prev_doc \\ nil)

  def check_document_schema(type, attrs, dataset, prev_doc)
      when is_binary(type) and is_binary(dataset) do
    enforce? = Barkpark.Content.Validation.enforce?(dataset)

    # ADVISE with nobody collecting skips work `Warnings.put/3` would drop (ENFORCE always runs).
    # Size first: an oversized document is refused 413 before every rule walks it to a 422.
    if enforce? or Barkpark.Content.Warnings.listening?() do
      with :ok <- Barkpark.Content.DocumentSize.check_write(attrs, prev_doc),
           do: do_check_document_schema(type, attrs, dataset, enforce?)
    else
      :ok
    end
  end

  def check_document_schema(_type, _attrs, _dataset, _prev_doc), do: :ok

  # The scope `WriteScope.put_scope_attrs/2` stamped on the attrs (string or
  # atom keys), as the keyword `Content.get_schema/3` reads — server-resolved,
  # never client-supplied, since the stamp already stripped the client's keys.
  defp stamped_scope(attrs) when is_map(attrs) do
    [
      workspace_id: Map.get(attrs, "workspace_id") || Map.get(attrs, :workspace_id),
      project_id: Map.get(attrs, "project_id") || Map.get(attrs, :project_id)
    ]
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
  end

  defp stamped_scope(_attrs), do: []

  # System-internal types BARKPARK ITSELF writes with no declared schema, by
  # design — this check exists for a STRANGER's undeclared type
  # (sanity.imageAsset, sanity.previewUrlSecret), never the platform's own
  # bookkeeping rows. Found by grepping every create_document/
  # upsert_document call site for a literal or module-attribute type with
  # no matching `priv/plugins/*/schemas/*.json` entry (task-3c085ff3fc199ba7
  # safety pass, 2026-10-10):
  #
  #   tag             — Studio's label/tag registry (TagRegistry,
  #                      studio_live/shared/paper.ex register_label/4)
  #   task            — Barkpark's OWN task ledger (Barkpark.Tasks) — `bp
  #                      task` itself would refuse EVERY write on an
  #                      enforcing dataset without this exemption
  #   listener        — fleet listener tracking (Barkpark.Tasks.Fleet)
  #   form_submission — Forms plugin intake (Plugins.Forms.Contract,
  #                      Plugins.Forms.Intake.create/2)
  #   form_endpoint   — Forms plugin's sibling type, same Contract module,
  #                      same no-schema shape; exempted defensively even
  #                      though no direct create/upsert call site was found
  #   ticket          — Tickets plugin (Plugins.Tickets.Thread) — found not
  #                      by the manual grep above but by
  #                      `SystemTypeExemptionCoverageTest`'s mechanical
  #                      re-derivation of it, the day this list shipped —
  #                      priv/plugins/tickets/ has no schemas/ directory
  #                      at all, so this one would have refused every
  #                      ticket create/reply on an enforcing dataset
  #
  # A NEW entry here needs the same grep first — this list is the record of
  # that audit, not a guess. `system_types/0` below exposes it to
  # `SystemTypeExemptionCoverageTest`, which re-runs that same grep as a
  # mechanical census on every test run — a list is a SNAPSHOT, and that
  # test is what keeps a newly-introduced schemaless write from silently
  # falling outside it again (it is also what caught `ticket` above).
  @system_types ~w(tag task listener form_submission form_endpoint ticket)

  @doc false
  @spec system_types() :: [String.t()]
  def system_types, do: @system_types

  defp do_check_document_schema(type, _attrs, _dataset, _enforce?) when type in @system_types,
    do: :ok

  defp do_check_document_schema(type, attrs, dataset, enforce?) do
    content = Map.get(attrs, "content") || Map.get(attrs, :content) || %{}
    title = Map.get(attrs, "title") || Map.get(attrs, :title)
    scope = stamped_scope(attrs)

    # task-3c085ff3fc199ba7 — `Content.get_schema/3` read ONCE here (not via
    # `validate_document_findings/5`, which would hide "no schema at all"
    # behind the same `{:ok, content, []}` an existing-but-satisfied schema
    # also returns, and would cost a SECOND read to tell them apart). A type
    # Barkpark has never declared a schema for (sanity.imageAsset,
    # sanity.previewUrlSecret, any other Sanity-internal or just-not-yet-
    # modeled type) used to write silently forever — no advisory, nothing to
    # enforce against, ever. It now gets the same ADVISE/ENFORCE treatment
    # every other schema violation already has, under the finding code
    # `unknown_type` (the SAME code `Validation`'s own richText block-member
    # check already uses for the analogous "unknown block _type" case).
    # task-dc9b751450c2c2c4 — a deskStructure's presets that do not fit their
    # list's type (warn-only; the desk leaves them out).
    presets =
      if type == "deskStructure" and is_map(content),
        do:
          Barkpark.Content.Validation.desk_preset_findings(
            Map.get(content, "items"),
            dataset,
            scope
          ),
        else: []

    case Content.get_schema(type, dataset, scope) do
      {:ok, schema} ->
        dispatch_schema_outcome(
          type,
          attrs,
          schema |> findings_for_schema(title, content) |> add_warnings(presets),
          enforce?
        )

      _ ->
        {:error, errors, findings, warnings} = unknown_type_outcome(type, dataset)
        desk = Barkpark.Content.Validation.desk_icon_findings(type, content)

        dispatch_schema_outcome(
          type,
          attrs,
          {:error, errors, findings, warnings ++ desk ++ presets},
          enforce?
        )
    end
  end

  defp add_warnings(outcome, []), do: outcome
  defp add_warnings({:ok, content, warnings}, more), do: {:ok, content, warnings ++ more}

  defp add_warnings({:error, errors, findings, warnings}, more),
    do: {:error, errors, findings, warnings ++ more}

  defp dispatch_schema_outcome(type, attrs, {:ok, _content, warning_findings}, _enforce?) do
    # task-292d6677b94916ef — a write with NO error-level violation used to
    # stop here with nothing emitted; a warning-level-only violation (an
    # array max/min, or any other rule the schema marks advisory) was lost.
    emit_warning_advisories(type, attrs, warning_findings)
    :ok
  end

  defp dispatch_schema_outcome(
         type,
         attrs,
         {:error, errors, findings, warning_findings},
         enforce?
       ) do
    emit_warning_advisories(type, attrs, warning_findings)

    if is_map(errors) and map_size(errors) > 0 do
      if enforce? do
        {:error, {:schema_validation_failed, errors, findings}}
      else
        emit_schema_advisories(type, attrs, errors, findings)
        :ok
      end
    else
      :ok
    end
  end

  # A type with no declared schema in this dataset — same `{:error, errors,
  # findings, warning_findings}` shape `findings_for_schema/3` produces for
  # an ordinary schema violation, so `dispatch_schema_outcome/4` above
  # ADVISEs or ENFORCEs it through the exact same door, no new dispatch
  # logic. The finding's path is the field-grouping convention
  # `top_level_field/1` reads (`"/" <> name`): there is no field to name, so
  # it names the document's own `_type`.
  defp unknown_type_outcome(type, dataset) do
    message =
      "unknown type #{inspect(type)} — no schema is declared for it in dataset #{inspect(dataset)}"

    finding = %{path: "/_type", message: message, code: :unknown_type, params: %{type_name: type}}
    {:error, %{"_type" => [message]}, [finding], []}
  end

  # One advisory per offending FIELD, each naming the field and every rule it
  # broke — the validator's own message text ("Required", "Must be at least 3
  # characters", "Must be at most 80 characters", "Does not match required
  # format") is the rule name a caller can act on. Severity "warning" (the dedup wall's advise band), never an
  # error: promotion is charter-forbidden (D5). `Warnings.put/3` drops silently
  # when no collector opened the queue, so a Studio LiveView calling the writer
  # directly never grows one.
  #
  # `findings` (task-3f46241a2a9c3656) is the SAME check_findings/3-derived
  # list the ENFORCE arm above already carries — grouped here by top-level
  # field (its `path`'s first segment) and attached as each entry's additive
  # `findings:` key, the same path/message/code/params shape
  # task-1dac662bed153203 standardized for the 422 `details`/`findings` pair.
  # `message`/`errors` grouping is UNCHANGED; only a new key is added.
  defp emit_schema_advisories(type, attrs, errors, findings) do
    pid = Map.get(attrs, "doc_id") || Map.get(attrs, :doc_id) || "(new)"

    errors
    |> Enum.sort_by(fn {field, _} -> to_string(field) end)
    |> Enum.each(fn {field, messages} ->
      field_findings =
        findings
        |> Enum.filter(&(top_level_field(&1.path) == to_string(field)))
        |> Enum.map(&finding_wire/1)

      Barkpark.Content.Warnings.put(
        "schema_validation",
        "#{type}/#{pid}: #{field} — #{messages |> List.wrap() |> Enum.join("; ")} " <>
          "(schema advisory; this dataset does not enforce schema validation)",
        "warning",
        %{findings: field_findings}
      )
    end)

    :ok
  end

  # task-292d6677b94916ef — the parallel advisory path for findings that never
  # reach `emit_schema_advisories/4` because `errors` (ERROR-level only) is
  # empty: a warning-level-only rule violation (array max/min today; any rule
  # the schema marks `"level": "warning"`). Fires regardless of `enforce?`,
  # since a warning-level rule never blocks a write either way — it only ever
  # feeds the advisory channel. Same grouped-by-field, `findings:`-keyed shape
  # `emit_schema_advisories/4` uses, so a consumer reads both the same way.
  defp emit_warning_advisories(_type, _attrs, []), do: :ok

  defp emit_warning_advisories(type, attrs, warning_findings) do
    pid = Map.get(attrs, "doc_id") || Map.get(attrs, :doc_id) || "(new)"

    warning_findings
    |> Enum.group_by(&top_level_field(&1.path))
    |> Enum.sort_by(fn {field, _} -> to_string(field) end)
    |> Enum.each(fn {field, field_findings} ->
      messages = field_findings |> Enum.map(& &1.message) |> Enum.join("; ")
      wire_findings = Enum.map(field_findings, &finding_wire/1)

      Barkpark.Content.Warnings.put(
        "schema_validation",
        "#{type}/#{pid}: #{field} — #{messages} (schema advisory; warning-level rule)",
        "warning",
        %{findings: wire_findings}
      )
    end)

    :ok
  end

  # A finding's `path` is always `"/" <> top-level-field-name[<rest>]` —
  # `Validation.run_findings/4`'s own convention for both flat and v2 schemas
  # (`top_path = "/" <> field.name`, nested paths extend it). Splitting on "/"
  # and taking the first segment reads the field name regardless of nesting.
  defp top_level_field("/" <> rest), do: rest |> String.split("/") |> List.first()
  defp top_level_field(_), do: nil

  # `Validation.finding()` (`%{path:, message:, code:, params:}`) onto the
  # wire — the same shape `Barkpark.Content.Errors`'s `finding_wire/1` builds
  # for the 422 `findings` array (task-1dac662bed153203), duplicated here
  # rather than exposed cross-module since both are tiny, one-line transforms
  # owned by the door that renders them.
  defp finding_wire(%{path: path, message: message, code: code, params: params}) do
    %{path: path, message: message, code: Atom.to_string(code), params: params}
  end

  @doc """
  Create or update a document. New docs are always created as drafts.

  `opts` is a keyword list carrying hook context:
    - `:source` — `:studio | :api | :cli | :worker` (default `:api`)
    - `:user_id` — string id of the acting user, or `nil`

  Fires `:before_save` synchronously before the DB write; on
  `{:halt, reason}` returns `{:error, {:halted, reason}}` and skips the
  write. Fires `:after_save` asynchronously after a successful write.
  """
  def create_document(type, attrs, dataset, opts \\ []),
    do: Door.admit(fn -> admitted_create_document(type, attrs, dataset, opts) end)

  @doc """
  Run the whole `create_document/4` pipeline and return the draft it WOULD
  write, without writing it: every refusal, pre-write fence, `:before_save`
  hook, schema check and field encryption runs, and the result is an unsaved
  `%Document{}` (its `id` is the existing draft row's id when one exists, else
  nil). No revision, event, audit row or `:after_save` hook.

  The mutate door's direct publish (`{"createOrReplace": doc, "publish": true}`)
  hands this to `Lifecycle.publish_built_draft/4`, so a document lands on its
  published row in one row write instead of a draft insert, a publish and a
  draft delete (task-6e2552cdeb223fa2).
  """
  @spec build_document(String.t(), map(), String.t(), keyword()) ::
          {:ok, Document.t()} | {:error, term()}
  def build_document(type, attrs, dataset, opts \\ []),
    do: create_document(type, attrs, dataset, Keyword.put(opts, :build_only, true))

  defp admitted_create_document(type, attrs, dataset, opts) do
    # Two envelope/user-field NAME COLLISIONS, refused BEFORE the envelope
    # coercion — [collide-refusal] for the mixed shape, [status-collision] for
    # a flat `status` that cannot be a lifecycle value. See each function for
    # its full reasoning. All four create-family verbs (create /
    # createOrReplace / createIfNotExists / replace) funnel through this one
    # function, so both gates cover the family rather than one instance.
    with :ok <- refuse_bare_id(attrs, :create),
         :ok <- refuse_versions_id(attrs),
         :ok <- refuse_orphan_top_level_keys(attrs),
         :ok <- refuse_colliding_status(attrs),
         :ok <- FixedDocuments.check_create(type, attrs, dataset, opts) do
      do_create_document_from_attrs(type, attrs, dataset, opts)
    end
  end

  defp do_create_document_from_attrs(type, attrs, dataset, opts) do
    # [own-status-field] The THIRD reading of a flat `status`, resolved from the
    # SCHEMA rather than from the value — see `declared_status_field?/4`. Asked
    # HERE, after the refusal above rather than before it, so the refusal path
    # keeps costing zero Repo reads (a property `writer_test` states in prose
    # and relies on: those cases run with no sandbox at all).
    attrs = from_envelope(attrs, declared_status_field?(type, attrs, dataset, opts))
    # Gyldendal parity E1.8 — a type with no `title` field fills the column from
    # `list_preview.title`; costs a schema read only when the title is blank.
    # A restore (`restore: true` on the mutate door) keeps the row's title as
    # it was exported, so it derives none.
    attrs =
      if Keyword.get(opts, :restore, false),
        do: attrs,
        else: TitleDerivation.maybe_derive(attrs, type, dataset, opts)

    raw_id = Map.get(attrs, "doc_id") || Map.get(attrs, :doc_id) || generate_id(type)
    doc_id = DraftId.draft_id(raw_id)

    attrs =
      attrs
      |> Map.put("doc_id", doc_id)
      |> Map.put("type", type)
      |> Map.put("dataset", dataset)
      |> Map.put_new("status", "draft")
      # The row id is forced to `drafts.<id>` above, so a caller-supplied
      # `"status":"published"` would be an incoherent draft-prefixed/published
      # row — coerce that one value to "draft". Task workflow statuses
      # (active/planning/completed/archived) pass through untouched; lifecycle
      # publish/unpublish write via Document.changeset directly, not here.
      |> Map.update("status", "draft", fn
        "published" -> "draft"
        s -> s
      end)
      |> Map.put("rev", generate_rev())

    # Fail-closed scope stamp (felix-w26): put_scope_attrs returns
    # {:ok, attrs} | {:error, reason} — a refused dataset resolution surfaces
    # here instead of silently stamping dataset_id=NULL. The stamp stays BEFORE
    # Sheets.hydrate_sheet_embed_snapshots (it reads the stamped scope keys).
    with :ok <- refuse_non_map_block_elements(attrs, opts),
         {:ok, attrs} <- WriteScope.put_scope_attrs(attrs, opts),
         attrs =
           attrs
           |> Sheets.maybe_recompute_sheet_formulas(type)
           |> Sheets.hydrate_sheet_embed_snapshots()
           # R2 chokepoint (id-less backfill, barkpark-obsidian): a Sanity-shaped
           # mutation (`create`/`createOrReplace`/`replace`) or the legacy create
           # controller can carry author-supplied `content["blocks"]` that lack ids.
           # Route them through the SAME `ensure_block_ids` the paper upsert path uses
           # so an id-less block can never reach storage from this entry either — the
           # continuous canvas keys its diff on block id, and an id-less block
           # projects to bpId:null → spurious insert-after → duplicate-block
           # corruption on the next edit. Additive (present ids preserved), idempotent.
           |> maybe_ensure_block_ids(opts),
         # THE PLUGIN PRE-WRITE TRANSFORMS (task-aed4f02e57d3a760): the last
         # attrs step, then the checks that judge the result — the position the
         # task brief re-sync and the task kind check held when this pipe named
         # them (the Tasks plugin declares both, in that order). With plugins
         # off the list is empty and the attrs pass through untouched.
         {:ok, attrs} <- PreWriteTransforms.run(PreWriteTransforms.list(), type, attrs),
         :ok <- refuse_malformed_label_spine(type, attrs) do
      do_create_document(type, attrs, dataset, doc_id, opts)
    end
  end

  # ── The label spine's CREATE-time half (task-e89f4a9ed2f5ce0b) ─────────────
  #
  # THE DEFECT WAS THE PARTIAL WRITE, NOT THE VALIDATION. `LabelSpine.validate/1`
  # was mounted at the publish wall ONLY (`AuthoringWall.enforce/5`'s
  # `label_gate`, reached from `Lifecycle.publish_document/4`). So
  # `bp task create --publish` — one caller intention, two server halves —
  # committed the create and THEN 422'd `label_spine` on the publish, stranding a
  # `drafts.<id>` no published-first reader can see while rc=0 and a printed
  # receipt read as success. A wall that rejects AFTER creating the draft is not
  # validating a write; it is committing half of one.
  #
  # This runs the SHAPE half BEFORE any row is persisted. It sits here — inside
  # `create_document/4`'s pre-write `with`, beside the pre-write checks — for
  # the same reason the two collision gates sit at the top of that function: all
  # four create-family verbs (create / createOrReplace / createIfNotExists /
  # replace) funnel through this one function, so the gate covers the family
  # rather than one instance.
  #
  # SCOPED TO `type:task`. The other walled type (`paper`) births published
  # through `Papers.BlockOps.upsert_paper/2`, which enforces the FULL wall on a
  # synthesized ref before its own Repo write and therefore never half-writes.
  #
  # NOT the full `validate/1`: a draft with no description and no tags is
  # unfinished, not malformed, and drafts stay free. `validate_shape/1` is the
  # judgeable subset — see its @doc and the LabelSpine moduledoc's RULING on why
  # the registry (`unknown_tag`) half stays publish-time.
  #
  # The tuple is `LabelSpine`'s own, so `Content.Errors.build/1` renders the
  # SAME 422 `label_spine` body (code / message / details) the publish wall
  # emits — one error shape for one rule, whichever door refused it.
  defp refuse_malformed_label_spine("task", attrs) do
    LabelSpine.validate_shape(Map.get(attrs, "content") || Map.get(attrs, :content) || %{})
  end

  defp refuse_malformed_label_spine(_type, _attrs), do: :ok

  # ── The transient-connection seam on the CREATE path ───────────────────────
  #
  # WHAT WAS BROKEN. The task dedup fence's `fetch_candidates/2` carries a
  # function-wide rescue that renders a pool fault as a NAMED, retryable 503
  # (`{:error, {:dedup_unavailable, _}}`). Its own comment says the rescue is on
  # the wrong side of the boundary: "That DBConnection.ConnectionError is raised
  # OUTSIDE this function, so the rescue/catch below never see it." Every OTHER
  # Repo call on the create path sits outside that guard — the `Content.
  # get_document` prev-doc lookup below, the four birth guards
  # (the Tasks plugin's `ChangeGuards` and `BirthGuards` pre-write fences,
  # task-d91ccf54d43b9800), and the
  # `Repo.insert` in `create_after_dedup/6`. A dropped checkout at any of them
  # propagated uncaught to Phoenix RenderErrors → `BarkparkWeb.ErrorJSON`, and
  # the caller got 500 `internal_error / "unknown error
  # (DBConnection.ConnectionError)"` — a TERMINAL shape for a TRANSIENT fault.
  # `BarkparkCloud.Sites.Deploy.transient_refusal?/1` grants retry grace by
  # matching the CODE, and `internal_error` is not on its transient list, so the
  # one condition that clears on its own was the one condition every caller was
  # told to escalate.
  #
  # THE FIX IS A REGION, NOT A CALL SITE. The rescue wraps the whole of
  # `do_create_document!/5` — prev-doc lookup, all four birth guards, the dedup
  # gate and the insert — because a checkout can be refused at ANY of them and
  # the caller's remedy is identical at all five: resend. The refusal is
  # `{:error, {:connection_unavailable, message}}`, which
  # `Barkpark.Content.Errors.build/1` renders as 503 `storage_unavailable` with
  # `reason: "connection_unavailable"` — the same transient shape
  # `{:dedup_unavailable, _}` already wears.
  #
  # BLAST RADIUS, STATED. This rescue covers `Writer.create_document/4` and
  # NOTHING ELSE. Its callers are the four Sanity-shaped create verbs through
  # `Content.Mutations` (create / createOrReplace / createIfNotExists /
  # replace — the door `bp task create` files through), `Tasks.Fleet.register`,
  # `Plugins.Github.Intake`, `Plugins.Tickets.Thread`, `Media.Assets`,
  # `Content.TagRegistry`, `BulldocsFormController`, the Studio field handler
  # and `mix onix.import`. `upsert_document/4` — every autosave, patch, block
  # op, media/sheets/forms/GitHub/papers/revision-restore write — is
  # DELIBERATELY NOT WRAPPED and still raises exactly as it did before; the
  # `:upsert_prev_doc_lookup` fault site below exists so a test can prove that
  # untouched door is untouched rather than asserting it in prose.
  #
  # NO FAIL-OPEN. `rescue e in DBConnection.ConnectionError` matches that one
  # struct. Nothing else is caught, nothing is reraised into a success, and no
  # arm returns `{:ok, _}` or an empty result — a fault becomes a named ERROR
  # tuple or it keeps propagating untouched. The task dedup pg_trgm fallback
  # is the precedent: narrow on purpose.
  defp do_create_document(type, attrs, dataset, doc_id, opts) do
    do_create_document!(type, attrs, dataset, doc_id, opts)
  rescue
    e in DBConnection.ConnectionError ->
      Logger.error(
        "Barkpark.Content.Writer.create_document/4: the database connection was lost mid-write " <>
          "(type=#{inspect(type)} dataset=#{inspect(dataset)} doc_id=#{inspect(doc_id)}) — " <>
          "answering 503 storage_unavailable/connection_unavailable. " <>
          "exception=#{Exception.message(e)}"
      )

      {:error, {:connection_unavailable, connection_fault_message(e)}}
  end

  # The caller-facing sentence. It must say the one thing a bare 500 never did:
  # the write is AMBIGUOUS. The draft row may already have landed before the
  # connection dropped, and a blind retry then walks into the dedup wall and
  # reads as a duplicate-of-itself refusal. So the message names the check.
  defp connection_fault_message(%DBConnection.ConnectionError{} = e) do
    "the database connection was lost while writing this document " <>
      "(#{Exception.message(e)}). Nothing was refused on its merits — this is " <>
      "transient, and the correct move is to resend the identical request. " <>
      "BUT THE WRITE IS AMBIGUOUS: the draft row may already have landed " <>
      "before the connection dropped. Check before retrying — for a task, " <>
      "`bp doc ls task --perspective drafts` lists the unpublished drafts in " <>
      "this dataset; otherwise re-read the document id you sent. If it is " <>
      "already there, publish or delete that draft instead of resending, or " <>
      "the retry will be refused as a duplicate of your own first attempt."
  end

  # Test-only fault seam, mirroring `Tenancy.WorkspaceBundle.inject_copy_fault!/0`
  # (PDS-D43) verbatim in intent: the SQL sandbox cannot produce a REAL rescuable
  # transport failure — a pool timeout under `Ecto.Adapters.SQL.Sandbox` arrives
  # as an ownership-shutdown EXIT and takes the test's own connection with it — so
  # the test raises the exact exception the live 500 carried, at the exact Repo
  # call it was raised at. The config value is `{site, exception_module, message}`
  # so the SAME seam proves both halves of the contract: a
  # `DBConnection.ConnectionError` becomes the named 503, and ANY OTHER exception
  # still propagates untouched. `nil` in every non-test env — one
  # `Application.get_env` on a path that is already about to hit Postgres.
  defp inject_write_fault!(site) do
    case Application.get_env(:barkpark, :writer_fault) do
      {^site, module, message} when is_atom(module) and is_binary(message) ->
        raise module, message

      _ ->
        :ok
    end
  end

  defp do_create_document!(type, attrs, dataset, doc_id, opts) do
    ctx = WriteScope.build_ctx(opts)

    # Transition gate first (the Tasks plugin's first pre-write fence,
    # `Tasks.ChangeGuards.transition_legal/6`: a side-effect-free refusal,
    # before dedup and :before_save), then the find-or-create gate (task-obsession layer 1): a
    # NEW kind:task birth is refused if it duplicates an existing task. The dedup
    # gate only fires when prev_doc is nil (a genuine create — updates/autosaves/
    # publishes pass straight through) and fails LOUD: a scan that times out or
    # dies returns {:error, {:dedup_unavailable, msg}} rather than filing the
    # task unchecked. content.dedup_bypass: true is the deliberate escape.
    # The dedup gate is the Tasks plugin's last pre-write fence.
    # A new unsafe link address is refused first (`LinkHrefFence`).
    fences = [{LinkHrefFence, :refuse_new} | PreWriteFences.list()]

    # THE PLUGIN PRE-WRITE FENCES (task-e5baaaa14ddf2e1c,
    # task-2978357a0701cd10, task-d91ccf54d43b9800). Declared by plugins via
    # `pre_write_fences/0`, resolved once above in load order, run in that one
    # order. The Tasks plugin's nine (transition legal, close reason lands with
    # a close, draft-only terminal, dataset twin, terminal criteria, criteria
    # required, born adjudicated, surface declared, find-or-create dedup) keep
    # the order they had when this chain named them. With plugins off the list
    # is empty and this step is `:ok`.
    with {:ok, prev_doc} <- previous_create_document(type, attrs, dataset, doc_id, opts),
         :ok <- PreWriteFences.run(fences, [type, attrs, dataset, doc_id, prev_doc, opts]) do
      create_after_dedup(type, attrs, dataset, doc_id, ctx, prev_doc, opts)
    end
  end

  defp previous_create_document(type, attrs, dataset, doc_id, opts) do
    inject_write_fault!(:prev_doc_lookup)

    if opts[:exclusive] == :clone do
      with :ok <- check_clone_destination(attrs, type, dataset, doc_id), do: {:ok, nil}
    else
      # Resolve an update target in the caller's workspace and project.
      case Content.get_document(doc_id, type, dataset, opts) do
        {:ok, doc} -> {:ok, doc}
        _ -> {:ok, nil}
      end
    end
  end

  defp create_after_dedup(type, attrs, dataset, doc_id, ctx, prev_doc, opts) do
    exclusive = opts[:exclusive] in [true, :clone]
    # THE CREATOR STAMP (task-aa3502ad7645afbd). Server-set, here, so the
    # `:before_save` payload below already carries it. See
    # `stamp_task_creator/6`.
    attrs = stamp_task_creator(type, attrs, prev_doc, doc_id, dataset, opts)

    # THE BIRTH FLAG (task-0ed428e843b83382). Also server-set, here, so the
    # `:before_save` nag below already sees the flag and stays quiet about
    # what was handled. See `flag_merge_gates_at_birth/6`.
    attrs = flag_merge_gates_at_birth(type, attrs, prev_doc, doc_id, dataset, opts)

    # XSS hardening: the raw mutate/Writer path stores content verbatim, so an
    # attacker-supplied content["body_html"] would persist and later be emitted
    # raw() to the anonymous /papers reader. Scrub it here (covers create AND
    # createOrReplace — both the insert and the prev_doc-update branch below run
    # off this attrs). Mirrors the BlockOps chokepoint for the ingest path.
    attrs = maybe_sanitize_paper_body_html(attrs, type)

    payload = %{
      event: :before_save,
      doc: attrs,
      dataset: dataset,
      prev_doc: prev_doc,
      ctx: ctx
    }

    case Barkpark.Plugins.Hooks.fire(:before_save, payload) do
      {:halt, reason} ->
        {:error, {:halted, reason}}

      :ok ->
        result =
          case prev_doc do
            # task-b6f9ff71d96c42aa — `exclusive: true` (the mutate door's `create`): the
            # caller checked the id was free, but a create racing it may have landed since.
            # Updating that row would put this writer's document over the other's with a
            # 200 for both (two CI shards both took one dataset lease, 2026-10-16). A row
            # that exists now is the 409 a create of an existing id gets.
            %Document{} when exclusive ->
              {:error, :conflict}

            %Document{} = existing ->
              # Field-encryption chokepoint: marked fields become ciphertext
              # BEFORE the changeset, so plaintext never reaches storage. A field
              # that cannot be sealed REJECTS the write (HIGH-3, fail closed).
              # The schema check (task-41a740fd6701ec28) rides the same `with`,
              # BEFORE encryption, so an enforcing dataset refuses on the
              # PLAINTEXT content the caller actually sent.
              with :ok <- check_document_schema(type, attrs, dataset, existing),
                   {:ok, enc_attrs} <-
                     maybe_encrypt_marked_fields(attrs, type, dataset, existing.doc_id) do
                enc_attrs =
                  enc_attrs
                  |> maybe_render_paper_body_html(type, dataset)
                  |> keep_row_owner(existing, opts)

                # [acrc-publish-atomicity-txn-boundary] The doc write and its
                # `mutation_events` row land or fail TOGETHER. Before this wrap
                # the `Repo.update` AUTO-COMMITTED and `tap_broadcast`'s
                # `save_event` (`Repo.insert!`) raised afterwards, leaving a
                # committed document no consumer ever hears about. The wrap is
                # deliberately narrow — encryption and paper-body rendering stay
                # OUTSIDE, so the transaction covers two INSERTs and nothing else.
                if Keyword.get(opts, :build_only) do
                  existing
                  |> Document.changeset(enc_attrs)
                  |> Ecto.Changeset.apply_action(:update)
                else
                  Broadcast.write_atomically(fn ->
                    existing
                    |> Document.changeset(enc_attrs)
                    |> fenced_or_plain_update(existing, opts)
                    |> Broadcast.tap_broadcast(
                      dataset,
                      type,
                      "update",
                      existing.rev,
                      Keyword.get(opts, :source, :api),
                      Keyword.get(opts, :user_id),
                      caller_context: Keyword.get(opts, :caller_context)
                    )
                  end)
                end
              end

            _ ->
              attrs =
                attrs
                |> scaffold_or_initial_values(type, dataset, opts)
                # Doctrine (pdd-t16): a paper born through the RAW mutate/Writer
                # path gets the same birth guarantee as upsert_paper — the
                # forced template on an explicit empty block list, doc.title
                # derived from the title block, and the article style stamp.
                # Additive: non-papers and block-less/legacy shapes untouched.
                |> maybe_apply_paper_template(type)

              # Encrypt AFTER scaffold/projection so the final projected field
              # values (the ciphertext-at-rest source of truth) are encrypted.
              # Schema-check AFTER scaffold/projection too and for the same
              # reason (task-41a740fd6701ec28): a schema-declared
              # `initial_values` default or a projected layout field SATISFIES a
              # `required` rule, so checking the pre-scaffold attrs would warn
              # about fields the schema itself just filled in.
              with :ok <- check_document_schema(type, attrs, dataset),
                   {:ok, enc_attrs} <-
                     maybe_encrypt_marked_fields(attrs, type, dataset, Map.get(attrs, "doc_id")) do
                enc_attrs = maybe_render_paper_body_html(enc_attrs, type, dataset)
                inject_write_fault!(:insert)

                # [acrc-publish-atomicity-txn-boundary] See the update branch:
                # birth is wrapped for the same reason, and a failed
                # `save_event` now un-births the row instead of stranding it.
                if Keyword.get(opts, :build_only) do
                  %Document{}
                  |> Document.changeset(enc_attrs)
                  |> Ecto.Changeset.apply_action(:insert)
                else
                  Broadcast.write_atomically(fn ->
                    enc_attrs
                    |> insert_created_document(type, dataset, doc_id, opts)
                    |> Broadcast.tap_broadcast(
                      dataset,
                      type,
                      "create",
                      nil,
                      Keyword.get(opts, :source, :api),
                      Keyword.get(opts, :user_id),
                      caller_context: Keyword.get(opts, :caller_context)
                    )
                  end)
                end
              end
          end

        # The other order of the same race: both found the id free and both inserted;
        # the later insert met the earlier one in the unique index.
        result = if exclusive, do: taken_is_conflict(result), else: result

        if Keyword.get(opts, :build_only),
          do: result,
          else: finish_deferred_after_save(result, payload)
    end
  end

  defp insert_created_document(attrs, type, dataset, doc_id, opts) do
    changeset = Document.changeset(%Document{}, attrs)

    if opts[:exclusive] == :clone do
      # Serialize insert-only writers and recheck both rows in the write
      # transaction. The unique index also covers concurrent draft writers
      # that skip the lock. A savepoint keeps their conflict local to the insert.
      InsertOnly.lock!(DraftId.published_id(doc_id), type, dataset)

      with :ok <- check_clone_destination(attrs, type, dataset, doc_id) do
        Repo.insert(changeset, mode: :savepoint)
      end
    else
      Repo.insert(changeset)
    end
  end

  defp check_clone_destination(attrs, type, dataset, doc_id) do
    ids = [doc_id, DraftId.published_id(doc_id)]
    workspace_id = attrs["workspace_id"] || :shared_only
    project_id = attrs["project_id"]

    # Use the stamped destination scope. Read both variants in one snapshot
    # so a concurrent publish or unpublish cannot move the row between reads.
    query =
      from(d in Document, where: d.type == ^type and d.doc_id in ^ids)
      |> Scope.scope_to_workspace(workspace_id, project_id)
      |> WriteScope.scope_to_dataset(dataset, workspace_id: workspace_id, project_id: project_id)

    if Repo.exists?(query), do: {:error, :conflict}, else: :ok
  end

  defp taken_is_conflict({:error, %Ecto.Changeset{errors: errors}} = error) do
    case Keyword.get(errors, :doc_id) do
      {_, meta} ->
        if Keyword.get(meta, :constraint) == :unique, do: {:error, :conflict}, else: error

      _ ->
        error
    end
  end

  defp taken_is_conflict(result), do: result

  @doc false
  def finish_deferred_after_save(result, payload) when is_map(payload) do
    result
    |> WriteScope.fire_after(:after_save, payload)
    |> Sheets.tap_sheet_writethrough()
  end

  @doc """
  Clone a document into a fresh draft. Copies `title` (with " (copy)"
  suffix) and the full `content` map verbatim, assigns a new id (`:doc_id`,
  else `generate_id/1`'s), and inserts via `create_document/4` so the draft
  prefix, status, and PubSub broadcast all go through the canonical write path.
  An existing draft or published row with that identity returns `{:error, :conflict}`.

  `:title_suffix` (task-141c0bba8070ef02) replaces the English `" (copy)"`
  with the caller's own (the Studio passes it in the workspace language). A
  caller that passes it also gets an untitled source copied as untitled,
  instead of the English `"Untitled (copy)"`. Without it the title is
  exactly as before.
  """
  @spec clone_document(map(), String.t(), String.t(), keyword()) ::
          {:ok, Document.t()} | {:error, term()}
  def clone_document(doc, type, dataset, opts \\ [])
      when is_map(doc) and is_binary(type) and is_binary(dataset) do
    {suffix, opts} = Keyword.pop(opts, :title_suffix)
    {new_id, opts} = Keyword.pop_lazy(opts, :doc_id, fn -> generate_id(type) end)
    {src_title, new_title} = copy_title(Map.get(doc, :title), suffix)
    src_content = doc |> clone_content(type, dataset) |> retitle_copy(src_title, new_title)

    create_document(
      type,
      %{
        "doc_id" => new_id,
        "title" => new_title,
        "status" => "draft",
        "content" => src_content
      },
      dataset,
      Keyword.put(opts, :exclusive, :clone)
    )
  end

  defp copy_title(title, nil) do
    src = title || "Untitled"
    {src, "#{src} (copy)"}
  end

  defp copy_title(title, suffix) when is_binary(suffix) do
    case title && String.trim(title) do
      blank when blank in [nil, "", "Untitled"] -> {title, nil}
      _ -> {title, title <> suffix}
    end
  end

  # The copy's own title source must carry the copy's title. The row's title is
  # re-derived from `content["title"]` on the next write, and a block write
  # projects `content["title"]` from the stored block list (a field block bound
  # to `title`, or a paper's locked title block), so a copy whose content still said the source
  # title reverted to it on its first edit, and the desk showed two documents
  # with the same name (task-970a40d1a252e649). Only a value that still equals the
  # source title is changed.
  # An untitled copy (a :title_suffix caller) keeps the source's own empty
  # title source untouched: there is no copy title to write into it.
  defp retitle_copy(content, _src_title, nil), do: content

  defp retitle_copy(%{} = content, src_title, new_title) do
    content
    |> then(fn c ->
      if Map.get(c, "title") == src_title, do: Map.put(c, "title", new_title), else: c
    end)
    |> then(fn c ->
      case Map.get(c, "blocks") do
        blocks when is_list(blocks) ->
          Map.put(c, "blocks", Enum.map(blocks, &retitle_block(&1, src_title, new_title)))

        _ ->
          c
      end
    end)
  end

  defp retitle_copy(content, _src_title, _new_title), do: content

  defp retitle_block(%{"role" => "title", "text" => text} = block, src_title, new_title)
       when text == src_title,
       do: Map.put(block, "text", new_title)

  # A document's stored Beta block list binds the title field with its own
  # value, which projects back onto content["title"] on the next block write.
  defp retitle_block(%{"fieldName" => "title", "value" => value} = block, src_title, new_title)
       when value == src_title,
       do: Map.put(block, "value", new_title)

  defp retitle_block(block, _src_title, _new_title), do: block

  # A sealed field is bound to its document (owner ruling #18 bind half), so a
  # copy written under a new id would be refused. Open the source's sealed
  # values; the create seals them again for the copy. A value that does not
  # open is left as it is and the create's own check refuses it.
  defp clone_content(doc, type, dataset) do
    content = Map.get(doc, :content) || %{}

    case {Map.get(doc, :doc_id), content} do
      {src_id, %{} = content} when is_binary(src_id) ->
        case Encryption.unseal_for_copy(
               content,
               type,
               dataset,
               Map.get(doc, :workspace_id),
               src_id
             ) do
          {:ok, plain} -> plain
          :error -> content
        end

      _ ->
        content
    end
  end

  # ── Initial values (Sanity-style schema-declared defaults) ────────────────
  #
  # When a schema declares an `initial_values` map, those keys pre-fill the
  # content of a newly created document. Provided values always win — the
  # initial_values map is a FLOOR, never a ceiling (an explicit null: InitialValues).
  #
  # Maps merge deeply. Lists do NOT merge (a provided list replaces the
  # initial list wholesale — recursive list merging is ambiguous and a
  # publisher who provides a list almost always means "use exactly this").
  #
  # Dynamic tokens resolved at create time only (`Content.Today`, workspace zone):
  #   * `"$today"`      → today's ISO-8601 date string (e.g. "2026-05-14")
  #   * `"$today.year"` → today's year as a 4-digit string (e.g. "2026")

  defp apply_initial_values(attrs, type, dataset, opts)
       when is_binary(type) and is_binary(dataset) do
    initial =
      case schema_for_create(type, dataset, attrs) do
        {:ok, %SchemaDefinition{initial_values: iv} = s} when is_map(iv) and map_size(iv) > 0 ->
          Today.resolve(iv, today(attrs, s, opts))

        _ ->
          nil
      end

    case initial do
      nil ->
        attrs

      iv ->
        provided = Map.get(attrs, "content") || %{}
        Map.put(attrs, "content", Barkpark.Content.InitialValues.merge(iv, provided))
    end
  end

  defp apply_initial_values(attrs, _type, _dataset, _opts), do: attrs

  # Today in the write's stamped workspace, else the schema's.
  defp today(attrs, schema, opts),
    do: Today.later([Keyword.get(stamped_scope(attrs), :workspace_id), schema.workspace_id], opts)

  # ── Exp-P3.1 — Create-from-Expectation scaffold ──────────────────────────
  #
  # On creating a new document of an EXPECTATION-BEARING type — a type whose
  # schema carries an EXPLICIT stored `layout` (e.g. `post`; see seeds) — the
  # Expectation is instantiated into `content["blocks"]`: one BOUND block per
  # layout field (valued from provided content / row title / prefill / empty)
  # plus the body region as free blocks (an empty paragraph placeholder when
  # none provided). Then `Projection.project/3` derives `content[fieldName]` +
  # `content["body"]` from those blocks — replacing the flat
  # `apply_initial_values` for these types.
  #
  # A type with NO explicit layout (a plain v1 schema relying only on flat
  # `initial_values`, or no schema at all) keeps the unchanged
  # `apply_initial_values` path. The explicit-layout gate is what marks a type
  # as Expectation-bearing here — a derived-default layout alone does not flip
  # an existing v1 type onto the block path (it would silently drop
  # initial_values keys that are not declared fields).
  # pdd-t16 — the Writer half of the paper birth guarantee. Mirrors the
  # upsert_paper chokepoint (block_ops.ex): seed on explicit [], derive title,
  # stamp article. Blocks live under content["blocks"] on this path.
  defp maybe_apply_paper_template(attrs, "paper") do
    alias Barkpark.Content.Papers.Template

    content = Map.get(attrs, "content") || %{}
    blocks = Map.get(content, "blocks")

    seeded = Template.maybe_seed(blocks, nil, %{"title" => Map.get(attrs, "title")})

    if is_list(seeded) do
      derived = Template.derive_title(%{"title" => Map.get(attrs, "title")}, seeded)
      styled = Template.stamp_article_style(%{"style" => content["style"]}, seeded)

      content =
        content
        |> Map.put("blocks", seeded)
        |> then(fn c ->
          case styled["style"] do
            s when is_binary(s) -> Map.put(c, "style", s)
            _ -> c
          end
        end)

      attrs
      |> Map.put("content", content)
      |> then(fn a ->
        case derived["title"] do
          t when is_binary(t) and t != "" -> Map.put(a, "title", t)
          _ -> a
        end
      end)
    else
      attrs
    end
  end

  defp maybe_apply_paper_template(attrs, _type), do: attrs

  # The schema a CREATE fills defaults and layout from. A scoped write (attrs
  # already stamped by `WriteScope.put_scope_attrs`) resolves the type in its
  # own scope, then its workspace, then the shared global layer, never another
  # workspace. With no stamp it keeps the historical global read. Before this,
  # every create read with no scope, which resolves `dataset` to the Default
  # workspace's dataset, so a tenant's document got Default's initial values
  # and layout.
  defp schema_for_create(type, dataset, attrs) do
    case stamped_scope(attrs) do
      [] ->
        Content.get_schema(type, dataset)

      scope ->
        case Content.resolve_schema(type, dataset, scope) do
          {:ok, schema} -> {:ok, schema}
          :error -> {:error, :not_found}
        end
    end
  end

  # A restore (`restore: true` on the mutate door, which `bp import` sends)
  # writes the document as it was exported: no schema initial values, no
  # layout scaffold and no projection. Block ids are still ensured, which is
  # a no-op for blocks that already carry them. Off by default.
  defp scaffold_or_initial_values(attrs, type, dataset, opts) do
    if Keyword.get(opts, :restore, false),
      do: maybe_ensure_block_ids(attrs, opts),
      else: scaffold_or_apply_initial_values(attrs, type, dataset, opts)
  end

  defp scaffold_or_apply_initial_values(attrs, type, dataset, opts)
       when is_binary(type) and is_binary(dataset) do
    case schema_for_create(type, dataset, attrs) do
      {:ok, %SchemaDefinition{layout: layout} = schema}
      when is_list(layout) and layout != [] ->
        if declares_blocks?(schema),
          do: apply_initial_values(attrs, type, dataset, opts),
          else: scaffold_expectation(attrs, schema, dataset, opts)

      _ ->
        # R2 chokepoint (id-less backfill). The earlier `maybe_ensure_block_ids`
        # in `create_document/4` runs BEFORE this step; `apply_initial_values`
        # can deep-merge a schema-declared `content["blocks"]` that lacks ids
        # AFTER it. Re-run the SAME chokepoint so the final block list is always
        # id-bearing. Additive + idempotent. A create that carries a block list
        # then projects it, as a patch does: bound fields, body and preview are
        # stored at birth, not after the first save (task-b43256e0d9d90733).
        attrs
        |> apply_initial_values(type, dataset, opts)
        |> maybe_ensure_block_ids(opts)
        |> maybe_project_created_content(dataset, opts)
    end
  end

  defp scaffold_or_apply_initial_values(attrs, type, dataset, opts),
    do: maybe_ensure_block_ids(apply_initial_values(attrs, type, dataset, opts), opts)

  # Project-on-create, with one difference from a patch: a `body` the caller
  # sent is kept. An importer that carries a rendered body beside blocks the
  # projection cannot render (Sanity-shaped `_type`/`children`) would otherwise
  # lose its text at birth.
  defp maybe_project_created_content(attrs, dataset, opts) do
    given_body = attrs |> Map.get("content") |> body_given()
    attrs = maybe_project_document_content(attrs, dataset, opts)

    case given_body do
      {:ok, body} -> put_in(attrs, ["content", "body"], body)
      :error -> attrs
    end
  end

  defp body_given(%{"body" => body}), do: {:ok, body}
  defp body_given(_content), do: :error

  # Build the scaffold block list from the schema's Expectation + provided
  # values, persist it under content["blocks"], and project. The row title
  # lives on the document row, not under content — it is folded in under
  # "title" so a bound title field-block picks it up, and re-derived into
  # content["title"] by projection (mirroring synthesize_blocks/3).
  defp scaffold_expectation(attrs, %SchemaDefinition{} = schema, dataset, opts) do
    %{layout: layout, prefill: prefill} = Content.resolve_expectation(schema)
    resolved = Today.resolve(prefill, today(attrs, schema, opts))
    {prefill, provided} = Content.InitialValues.cancel(resolved, attrs["content"])

    values =
      provided
      |> Map.put_new("title", Map.get(attrs, "title"))
      |> drop_nil_values()

    case Map.get(provided, "blocks") do
      [_ | _] = given ->
        keep_given_blocks(attrs, provided, given, values, layout, prefill, dataset, schema)

      _ ->
        scaffold_blocks(attrs, provided, values, layout, prefill, dataset, schema)
    end
  end

  # A create that carries its own block list authored the document: keep it
  # (task-ca8ea94527d39fa0 — the scaffold used to replace it). Prefill fills
  # only the layout fields the create leaves empty: bound by no given block and
  # absent from the given content.
  defp keep_given_blocks(attrs, provided, given, values, layout, prefill, dataset, schema) do
    bound = for %{"fieldName" => name} <- given, is_binary(name), into: MapSet.new(), do: name

    fills =
      for %{"kind" => "field", "name" => name} <- layout,
          not MapSet.member?(bound, name),
          not Map.has_key?(values, name),
          Map.has_key?(prefill, name),
          into: %{},
          do: {name, Map.get(prefill, name)}

    blocks =
      given
      |> BlockOps.ensure_persisted_block_ids()
      |> BlockOps.normalize_render_shapes()

    content =
      provided
      |> Map.merge(fills)
      |> Map.put("blocks", blocks)
      |> Projection.project(blocks, doc_render_opts(dataset, schema.name, attrs))

    content =
      case body_given(provided) do
        {:ok, body} -> Map.put(content, "body", body)
        :error -> content
      end

    Map.put(attrs, "content", content)
  end

  defp scaffold_blocks(attrs, provided, values, layout, prefill, dataset, schema) do
    # R2 chokepoint (id-less backfill). `Synthesis.scaffold` mints synth ids for
    # every bound field-block, but the body region can be a caller-provided
    # `%{"blocks" => [...]}` reused VERBATIM (see `scaffold_body_blocks/2`) whose
    # free blocks may be id-less. Fill ids BEFORE projection so `content["blocks"]`
    # AND the projected `content["body"]["blocks"]` (a copy of the free blocks)
    # carry the SAME ids — no id mismatch between the two mirrors. Additive +
    # idempotent (the scaffold's synth ids survive byte-identical).
    blocks =
      layout
      |> Synthesis.scaffold(values, prefill, schema.fields || [])
      |> BlockOps.ensure_persisted_block_ids()
      # Canonicalize any flat-string list item the scaffold body carried (the
      # obsidian list-item-crash fix) — additive + idempotent + render-preserving,
      # so a scaffold with no list (or only canonical lists) is byte-identical.
      |> BlockOps.normalize_render_shapes()

    content =
      provided
      |> Map.put("blocks", blocks)
      |> Projection.project(blocks, doc_render_opts(dataset, schema.name, attrs))

    Map.put(attrs, "content", content)
  end

  defp drop_nil_values(map) when is_map(map) do
    Enum.reduce(map, %{}, fn {k, v}, acc ->
      if is_nil(v), do: acc, else: Map.put(acc, k, v)
    end)
  end

  @doc false
  def deep_merge(a, b) when is_map(a) and is_map(b) do
    Map.merge(a, b, fn _k, av, bv ->
      cond do
        is_map(av) and is_map(bv) -> deep_merge(av, bv)
        true -> bv
      end
    end)
  end

  def deep_merge(_a, b), do: b

  @doc false
  defdelegate resolve_dynamics(term), to: Today

  # ── Legacy upsert (for backward compat) ───────────────────────────────────

  @doc """
  Upsert a document — used by autosave and patch paths.

  `opts` accepts `:source` and `:user_id`. Fires `:before_save` and
  `:after_save` around the DB write, same contract as `create_document/4`.
  """
  def upsert_document(type, attrs, dataset, opts \\ []),
    do: Door.admit(fn -> fixed_then(type, attrs, dataset, opts, &admitted_upsert_document/4) end)

  # A type with fixed documents takes no new one (Content.FixedDocuments).
  defp fixed_then(type, attrs, dataset, opts, write) do
    with :ok <- FixedDocuments.check_create(type, attrs, dataset, opts),
         do: write.(type, attrs, dataset, opts)
  end

  defp admitted_upsert_document(type, attrs, dataset, opts) do
    # [own-status-field], patch/autosave half: the same schema question the
    # create door asks, asked here so a flat `status` reaches the same place on
    # both doors. A document whose type declares its own `status` field would
    # otherwise have that field lifted away by an UPDATE after surviving its
    # create.
    attrs = from_envelope(attrs, declared_status_field?(type, attrs, dataset, opts))
    # Gyldendal parity E1.8 — see create: the autosave/patch door derives the
    # title the same way, so an existing titleless row is back-filled on save.
    attrs = TitleDerivation.maybe_derive(attrs, type, dataset, opts)
    raw_id = Map.get(attrs, "doc_id") || Map.get(attrs, :doc_id)
    doc_id = raw_id && DraftId.draft_id(raw_id)

    attrs =
      attrs
      |> Map.put("doc_id", doc_id)
      |> Map.put("type", type)
      |> Map.put("dataset", dataset)
      |> Map.put_new("status", "draft")
      # The row id is forced to `drafts.<id>` above, so a caller-supplied
      # `"status":"published"` would be an incoherent draft-prefixed/published
      # row — coerce that one value to "draft". Task workflow statuses
      # (active/planning/completed/archived) pass through untouched; lifecycle
      # publish/unpublish write via Document.changeset directly, not here.
      |> Map.update("status", "draft", fn
        "published" -> "draft"
        s -> s
      end)
      |> Map.put("rev", generate_rev())

    # Fail-closed scope stamp (felix-w26): mirror of create_document/4 — a
    # refused dataset resolution errors out here, never a silent NULL stamp.
    # The stamp stays BEFORE Sheets.hydrate_sheet_embed_snapshots and the
    # body_html render path (both read the stamped scope keys).
    with :ok <- refuse_non_map_block_elements(attrs, opts),
         {:ok, attrs} <- WriteScope.put_scope_attrs(attrs, opts),
         attrs =
           attrs
           |> Sheets.maybe_recompute_sheet_formulas(type)
           |> Sheets.hydrate_sheet_embed_snapshots()
           # R2 chokepoint (id-less backfill, barkpark-obsidian): the Sanity-shaped
           # `patch` mutation and the autosave/upsert path can carry id-less
           # `content["blocks"]`. Fill ids BEFORE projection (projection reads block
           # ids, it never mints them) so the persisted + projected blocks all carry
           # a stable id — the canvas-diff prerequisite. Additive, idempotent.
           |> maybe_ensure_block_ids(opts)
           # Project-on-write on the DOCUMENT path (Exp-P3.1): a whole-doc write that
           # carries content["blocks"] re-derives content[fieldName]/content["body"]
           # from those blocks — the same project-on-write the paper path runs.
           # Projection stays the SOLE writer of those keys; a write WITHOUT blocks
           # (legacy field-map save) skips it untouched.
           |> maybe_project_document_content(dataset, opts)
           # XSS hardening (mirror of create_after_dedup): scrub a verbatim
           # content["body_html"] on the patch/autosave path so poisoned markup
           # never persists as a draft that publish later promotes unchanged.
           |> maybe_sanitize_paper_body_html(type),
         # Same plugin pre-write transforms as the create path, at the position
         # the brief re-sync and kind check held — this is the door a `patch`
         # comes through (task-aed4f02e57d3a760).
         {:ok, attrs} <- PreWriteTransforms.run(PreWriteTransforms.list(), type, attrs) do
      do_upsert_document(type, attrs, dataset, doc_id, opts)
    end
  end

  # Scrub an untrusted verbatim `content["body_html"]` on a paper write. Papers
  # carrying `content["blocks"]` still get scrubbed here (the reader serves the
  # body_html cache only when there are no blocks, but the cache on this generic
  # path is caller-supplied, not re-rendered — so it is never trusted). Every
  # non-paper type and any paper without a string body_html passes through
  # byte-identical.
  defp maybe_sanitize_paper_body_html(
         %{"content" => %{"body_html" => html} = content} = attrs,
         "paper"
       )
       when is_binary(html) do
    id = Map.get(attrs, "doc_id") || Map.get(attrs, :doc_id)
    Map.put(attrs, "content", Map.put(content, "body_html", HtmlSanitizer.sanitize(html, id: id)))
  end

  defp maybe_sanitize_paper_body_html(attrs, _type), do: attrs

  # A block-backed Paper's PortableDoc blocks are the source of truth. The
  # generic document writer used to sanitize but otherwise preserve a caller's
  # body_html, so a patch could change blocks while retaining stale HTML and a
  # still-current renderer stamp. Re-render AFTER field encryption/template
  # normalization and immediately before the changeset, making blocks + cache +
  # stamp one atomic row write. HTML-only legacy papers keep the sanitizer path.
  defp maybe_render_paper_body_html(%{"content" => content} = attrs, "paper", dataset)
       when is_map(content) do
    case Projection.read_blocks(content) do
      blocks when is_list(blocks) ->
        scope = [
          workspace_id: Map.get(attrs, "workspace_id"),
          project_id: Map.get(attrs, "project_id")
        ]

        render_opts =
          Labels.paper_render_opts(dataset, Map.get(content, "style"), scope)

        content =
          content
          |> Map.put("body_html", Render.render_blocks(blocks, render_opts))
          |> Map.put("body_html_sv", Render.body_html_render_version())

        Map.put(attrs, "content", content)

      nil ->
        # No blocks to render from, so nothing on this write was server-rendered
        # and any "body_html_sv" in the payload is caller-controlled. Under a
        # stamp-vs-digest reader rule that is a classification switch a client
        # can flip (sv == digest pins a paper at 422; sv != digest forces the
        # overwrite branch). Provenance is server-derived only — strip it.
        Map.put(attrs, "content", Map.delete(content, "body_html_sv"))
    end
  end

  defp maybe_render_paper_body_html(attrs, _type, _dataset), do: attrs

  # AN UPDATE NEVER MOVES A ROW (task-60f53b3ab9cc6bb0). `put_scope_attrs/2`
  # stamps the RESOLVED write scope, which is right for a birth and wrong for an
  # update whenever it differs from the row being updated. A key-absent write
  # resolves its scope independently of the row it read: no caller -> the
  # seeded Default; a single-workspace caller -> that workspace (inferred); a
  # `:shared_only` caller reads only shared (NULL-workspace) rows yet stamps
  # its inferred workspace. Each moved an existing row into a tenant it did not
  # belong to, and audited the write there (probed on main; pinned by
  # test/barkpark/content/patch_keeps_row_workspace_test.exs).
  #
  # When the stamp names a different workspace than the row, drop the scope
  # keys so the changeset leaves the row's own workspace_id / project_id /
  # dataset_id (and the provenance that explains them) untouched. The write is
  # then audited under the row's workspace (`tap_broadcast` reads the updated
  # row). A stamp that AGREES with the row passes through unchanged, so every
  # scoped write, and any same-workspace project/dataset backfill, is
  # byte-identical to before. Nothing here widens who can write the row: the
  # prev-doc read above already decided that, under the caller's scope.
  @row_scope_keys ~w(workspace_id project_id dataset_id scope_source)

  defp keep_row_scope(attrs, %Document{workspace_id: row_ws}) do
    if Map.has_key?(attrs, "workspace_id") and Map.get(attrs, "workspace_id") != row_ws,
      do: Map.drop(attrs, @row_scope_keys),
      else: attrs
  end

  # OWNER RULING 2026-10-03 #9 — no claim-on-edit. An UPDATE keeps the row's
  # STORED owner: `put_scope_attrs` stamps the acting user on every non-admin
  # write, so without this one member's patch to the shared unowned base made
  # the row theirs and hid it from every other member. Only creates stamp the
  # actor. An admin (see-all) caller may still reassign with an explicit
  # `owner_id`, as on create.
  defp keep_row_owner(attrs, %Document{owner_id: stored}, opts) do
    case Keyword.get(opts, :caller_context) do
      %Barkpark.Content.CallerContext{is_admin: true} when is_map_key(attrs, "owner_id") ->
        attrs

      _ ->
        if Map.has_key?(attrs, "owner_id") or Map.has_key?(attrs, :owner_id),
          do: attrs |> Map.delete(:owner_id) |> Map.put("owner_id", stored),
          else: attrs
    end
  end

  defp do_upsert_document(type, attrs, dataset, doc_id, opts) do
    ctx = WriteScope.build_ctx(opts)

    # Scope the prev-doc lookup to the writer's workspace/project (mirror of
    # create_document:654). An UNSCOPED lookup here would resolve (and then UPDATE/overwrite) another workspace's row sharing the (doc_id, type,
    # dataset) leaf — the write-path scoping gap. Scoped, a same-id write from
    # a different workspace sees no prev_doc and inserts its own row.
    #
    # NOT WRAPPED IN THE CREATE PATH'S CONNECTION RESCUE, ON PURPOSE. This fault
    # site exists so `writer_connection_fault_test.exs` can PROVE the boundary:
    # the identical injected `DBConnection.ConnectionError` that the create door
    # now names as a 503 still propagates uncaught from the upsert door, so the
    # blast radius of that rescue is a measured fact rather than a claim in a
    # comment. Widening it to every autosave/patch/media/sheets/forms/GitHub
    # write is a separate contract change with its own callers to survey.
    inject_write_fault!(:upsert_prev_doc_lookup)

    prev_doc =
      case doc_id && Content.get_document(doc_id, type, dataset, opts) do
        {:ok, d} -> d
        _ -> nil
      end

    attrs = TitleDerivation.follow_on_upsert(attrs, type, dataset, doc_id, prev_doc, opts)
    # Transition gate (`Tasks.ChangeGuards.transition_legal/6`, the first
    # pre-write fence) immediately after prev-doc resolution, BEFORE
    # :before_save fires — a refusal is side-effect-free (the pre-write check
    # position precedent).
    #
    # THE BIRTH GUARDS RIDE HERE TOO (cch-w28, D331). This function has its own
    # INSERT branch (`upsert_after_gate`'s `_ ->` clause, `%Document{} |>
    # changeset |> Repo.insert()`), reached whenever `prev_doc` is nil — which
    # is the same definition of birth `do_create_document` uses. Until now that
    # branch called NEITHER birth guard, so `POST /api/documents/task`
    # (LegacyController.create, `source: :api`) filed a brand-new task row
    # straight past both fences: measured 201 for an epic filing with no
    # `surface` and past the shipped PDS birth fence for `disposition` as well.
    # Both guards head-match on `prev_doc == nil`, so every UPDATE arriving here
    # (autosave, patch merges, media/sheets/GitHub/forms/revision-restore) is
    # structurally untouched — they no-op on a live row exactly as they do on
    # the create path.
    # THE DEDUP GATE RIDES HERE TOO (pds-bl-upsert-insert-branch-ungated-birth).
    # Run-proven before this line existed: the create path refused a
    # near-duplicate ({:error, {:duplicate_task, _}}) while
    # `Content.upsert_document` on the SAME attrs and an unseen doc_id BIRTHED
    # it (drafts.<id> persisted). `check_new_task/5` head-matches on
    # `prev_doc == nil` exactly like the two birth guards above, so every
    # UPDATE arriving here (autosave, patch merges, block ops, forms) is
    # structurally untouched — parity with `do_create_document:175`.
    fences = [
      {InsertOnly, :refuse_existing},
      {LinkHrefFence, :refuse_new} | PreWriteFences.list()
    ]

    # THE PLUGIN PRE-WRITE FENCES (task-e5baaaa14ddf2e1c,
    # task-2978357a0701cd10, task-d91ccf54d43b9800). Declared by plugins via
    # `pre_write_fences/0`, resolved once above in load order, run in that one
    # order. The Tasks plugin's nine (transition legal, close reason lands with
    # a close, draft-only terminal, dataset twin, terminal criteria, criteria
    # required, born adjudicated, surface declared, find-or-create dedup) keep
    # the order they had when this chain named them. `Content.InsertOnly` runs
    # first: an insert-only write that read a row is refused before any of them.
    with :ok <- PreWriteFences.run(fences, [type, attrs, dataset, doc_id, prev_doc, opts]) do
      upsert_after_gate(type, attrs, dataset, doc_id, ctx, prev_doc, opts)
    end
  end

  defp upsert_after_gate(type, attrs, dataset, doc_id, ctx, prev_doc, opts) do
    # THE CREATOR STAMP (task-aa3502ad7645afbd). This door has its own INSERT
    # branch (`do_upsert_after_gate`'s `_ ->` clause), which is a BIRTH by the
    # same definition every birth guard above uses — so the stamp rides here
    # too, or `POST /api/documents/task` would file an unattributable row.
    attrs = stamp_task_creator(type, attrs, prev_doc, doc_id, dataset, opts)

    # The birth flag rides this door's INSERT branch for the same reason.
    attrs = flag_merge_gates_at_birth(type, attrs, prev_doc, doc_id, dataset, opts)

    # The UPDATE half of the mutate-path schema check (task-41a740fd6701ec28).
    # One call covers both branches below: `attrs` reaching here is already the
    # FINAL whole-document content (patch merging, projection and block-id fill
    # all ran in `upsert_document/4`), so there is no pre-merge shape to warn
    # about. Placed before `:before_save` fires so an enforcing refusal is
    # side-effect-free — the pre-write check position precedent.
    with :ok <- check_document_schema(type, attrs, dataset, prev_doc) do
      do_upsert_after_gate(type, attrs, dataset, ctx, prev_doc, opts)
    end
  end

  defp do_upsert_after_gate(type, attrs, dataset, ctx, prev_doc, opts) do
    payload = %{
      event: :before_save,
      doc: attrs,
      dataset: dataset,
      prev_doc: prev_doc,
      ctx: ctx
    }

    case Barkpark.Plugins.Hooks.fire(:before_save, payload) do
      {:halt, reason} ->
        {:error, {:halted, reason}}

      :ok ->
        result =
          case prev_doc do
            %Document{} = existing ->
              # Field-encryption chokepoint (mirror of create_document). Fail
              # closed: a marked field that cannot be sealed rejects the write.
              with {:ok, enc_attrs} <-
                     maybe_encrypt_marked_fields(attrs, type, dataset, existing.doc_id) do
                enc_attrs =
                  enc_attrs
                  |> keep_row_scope(existing)
                  |> keep_row_owner(existing, opts)
                  |> maybe_render_paper_body_html(type, dataset)

                # [acrc-publish-atomicity-txn-boundary] The doc write and its
                # `mutation_events` row land or fail TOGETHER. Before this wrap
                # the `Repo.update` AUTO-COMMITTED and `tap_broadcast`'s
                # `save_event` (`Repo.insert!`) raised afterwards, leaving a
                # committed document no consumer ever hears about. The wrap is
                # deliberately narrow — encryption and paper-body rendering stay
                # OUTSIDE, so the transaction covers two INSERTs and nothing else.
                Broadcast.write_atomically(fn ->
                  existing
                  |> Document.changeset(enc_attrs)
                  |> fenced_or_plain_update(existing, opts)
                  |> Broadcast.tap_broadcast(
                    dataset,
                    type,
                    "update",
                    existing.rev,
                    Keyword.get(opts, :source, :api),
                    Keyword.get(opts, :user_id),
                    caller_context: Keyword.get(opts, :caller_context)
                  )
                end)
              end

            _ ->
              with {:ok, enc_attrs} <-
                     maybe_encrypt_marked_fields(attrs, type, dataset, Map.get(attrs, "doc_id")) do
                enc_attrs = maybe_render_paper_body_html(enc_attrs, type, dataset)

                # [acrc-publish-atomicity-txn-boundary] See the update branch:
                # birth is wrapped for the same reason, and a failed
                # `save_event` now un-births the row instead of stranding it.
                Broadcast.write_atomically(fn ->
                  InsertOnly.insert(enc_attrs, type, dataset, opts)
                  |> Broadcast.tap_broadcast(
                    dataset,
                    type,
                    "create",
                    Keyword.get(opts, :forked_from_rev),
                    Keyword.get(opts, :source, :api),
                    Keyword.get(opts, :user_id),
                    caller_context: Keyword.get(opts, :caller_context)
                  )
                end)
              end
          end

        if Keyword.get(opts, :defer_after_save, false) do
          defer_after_save(result, payload)
        else
          finish_deferred_after_save(result, payload)
        end
    end
  end

  @doc false
  def take_deferred_after_save do
    Process.delete(:barkpark_deferred_after_save)
  end

  @doc false
  def clear_deferred_after_save do
    Process.delete(:barkpark_deferred_after_save)
    :ok
  end

  defp defer_after_save({:ok, %Document{}} = result, payload) do
    Process.put(:barkpark_deferred_after_save, {result, payload})
    result
  end

  defp defer_after_save(result, _payload), do: result

  # ── THE CREATOR STAMP (task-aa3502ad7645afbd) ────────────────────────────────
  #
  # THE INVARIANT: `content.created_by` on a task document is a fact the SERVER
  # wrote about the request, never a field the request supplied. A body key of
  # that name is DISCARDED on the way in — on a birth it is replaced by the
  # calling principal, on an update it is replaced by whatever the stored row
  # already carried — so no request body can reach the stored value on any
  # write, in either direction. That is the same shape `:source` already has
  # (server-set on every HTTP door), and it is the whole point: the ledger has
  # been burned by treating a self-reported label as proof, and a client-
  # supplied creator would be exactly that.
  #
  # THE SOURCE IS THE PRINCIPAL, not the door: `CallerContext.actor_stamp/1`
  # already answers "who to name on a record this caller writes", and it is
  # what the revision path records. An api_token yields
  # `{"api_token", <token id>}`, a Studio user session `{"user", <user id>}`.
  #
  # WHAT COUNTS AS A BIRTH. Not "the writer loaded no `prev_doc`": that lookup
  # is DRAFTS-EXACT, and every create-family write targets `drafts.<id>`, so an
  # EDIT of a published-only row arrives with a nil `prev_doc` and would be
  # stamped as a birth (task-a0c531e0082a788c — it was, on 3 live rows, and the
  # publish promoted the editor onto a row born weeks earlier). A birth is a
  # write with no PUBLISHED counterpart either; when one exists, its own
  # `created_by` is restored exactly as the update arm restores a draft's.
  #
  # WHO GETS STAMPED, AND WHO HONESTLY DOES NOT. The stamp is written only when
  # the principal has an IDENTITY to name — a non-nil `actor_id` — and only when
  # the write is not replication:
  #
  #   * `/v1/data/mutate` (MutateController) and `POST /api/documents/:type`
  #     (LegacyController) carry a `:caller_context` built from the verified
  #     bearer token, so both stamp.
  #   * The Studio LiveView (`studio_live/shared.ex`, `source: :studio`) carries
  #     a user-session context, so it stamps `{"user", <id>}`.
  #   * `bp task create` and the MCP `task_create` tool are CLIENTS of the two
  #     HTTP doors above (they POST `/v1/tasks`, which resolves through
  #     `Content.apply_mutations`), so they inherit the stamp — there is no
  #     third birth path to teach.
  #   * `Sync.Applier` (`source: :sync`) is EXEMPT and checked first, for the
  #     sibling guards' reason: replication mirrors an upstream row VERBATIM,
  #     and an upstream row's own `created_by` must survive the copy rather than
  #     be overwritten with the replica's identity.
  #   * The inbound GitHub bridge (`Github.Intake`, `source: :github`) and the
  #     background workers pass no `:caller_context`, so they yield a nil
  #     `actor_id` and are left UNSTAMPED. That is deliberate: a birth with
  #     nobody to name reads as unattributed, which is the truth, rather than as
  #     `"anonymous"`, which would be a value a reader could mistake for one.
  #
  # NOTHING IS REFUSED. This buys traceability, not prevention — the
  # unadjudicated-birth WARN above is the precedent, and this tier is quieter
  # still: an unattributable birth lands with no stamp and no log line, because
  # the ABSENCE of the key is itself the greppable signal
  # (`content.created_by is null`), unlike a disposition whose absence is
  # indistinguishable from a legacy row.
  #
  # PRE-EXISTING ROWS STAY HONESTLY UNATTRIBUTED. There is no backfill: the
  # ~9,075 rows born before this have no creator to recover, and the update arm
  # below is what keeps them that way — a patch to a legacy row DROPS a
  # body-supplied `created_by` rather than crediting whoever touched the row
  # next, which is the exact failure the row was filed against. The
  # published-counterpart arm extends that to the EDIT of a legacy row through
  # the create family: it restores the counterpart's `nil`, so the twin stays
  # unstamped and the publish has nothing to promote.
  defp stamp_task_creator("task", attrs, prev_doc, doc_id, dataset, opts) do
    if Keyword.get(opts, :source, :api) == :sync do
      attrs
    else
      put_created_by(attrs, resolved_created_by(prev_doc, doc_id, dataset, opts))
    end
  end

  defp stamp_task_creator(_type, attrs, _prev_doc, _doc_id, _dataset, _opts), do: attrs

  # THE MERGE-GATE BIRTH FLAG (task-0ed428e843b83382, part 3 of the
  # task-d1654bf0d20d5009 ruling). A criterion that OPENS with the MERGE-GATED
  # marker and carries no `merge_gate` key is born with `merge_gate: true`, so
  # the flag (the only signal `Tasks.Close`'s autostamp reads) and the prose
  # never disagree from the row's first moment. The predicate, the measured
  # population behind it and the explicit-intent rule are in
  # `Barkpark.Tasks.Criteria.flag_leading_merge_gates/1`.
  #
  # BIRTH ONLY, on the same definition the creator stamp uses: no drafts-exact
  # `prev_doc` AND no published counterpart. An edit of a published-only row
  # mints a draft twin that `prev_doc` cannot see, and flagging there would
  # be a backfill riding an edit, which this row rules out. `Sync.Applier`
  # (`source: :sync`) is exempt: replication mirrors the upstream row verbatim.
  #
  # The author is TOLD, on the advisory channel, which indices the server
  # flagged and how to opt out. A silent server-side edit to what someone
  # just wrote is the wrong kind of helpful.
  defp flag_merge_gates_at_birth("task", attrs, nil = _prev_doc, doc_id, dataset, opts) do
    with false <- Keyword.get(opts, :source, :api) == :sync,
         {key, content} when is_binary(key) or is_atom(key) <- content_entry(attrs),
         list when is_list(list) <- Map.get(content, "acceptance_criteria"),
         {flagged_list, [_ | _] = flagged} <- Criteria.flag_leading_merge_gates(list),
         nil <- published_counterpart(doc_id, dataset, opts) do
      Warnings.put(
        "merge_gate_flagged_at_birth",
        "acceptance_criteria #{inspect(flagged)} open with the MERGE-GATED marker, so the " <>
          "server set \"merge_gate\": true on them: the close-time autostamp keys on the " <>
          "FLAG, and a lead merge now flips them. If one only MENTIONS merge-gating, write " <>
          "\"merge_gate\": false on it; an explicit value is never overridden.",
        "advisory"
      )

      Map.put(attrs, key, Map.put(content, "acceptance_criteria", flagged_list))
    else
      _ -> attrs
    end
  end

  defp flag_merge_gates_at_birth(_type, attrs, _prev_doc, _doc_id, _dataset, _opts), do: attrs

  defp content_entry(attrs) when is_map(attrs) do
    cond do
      is_map(Map.get(attrs, "content")) -> {"content", Map.get(attrs, "content")}
      is_map(Map.get(attrs, :content)) -> {:content, Map.get(attrs, :content)}
      true -> nil
    end
  end

  defp content_entry(_), do: nil

  # An UPDATE (a drafts-exact `prev_doc`) restores whatever the stored row
  # carried, which is `nil` for every row born before this shipped. The
  # caller's own value never survives either way.
  defp resolved_created_by(%Document{content: content}, _doc_id, _dataset, _opts)
       when is_map(content),
       do: Map.get(content, "created_by")

  # NO `prev_doc` IS NOT YET A BIRTH (task-a0c531e0082a788c). `prev_doc` is the
  # DRAFTS-EXACT lookup, and the create family always writes `drafts.<id>` — so
  # editing a PUBLISHED-only row mints a twin no drafts-exact lookup can see,
  # and the stamp read that as a birth and credited the EDITOR as the filer,
  # which the publish then promoted onto a row born weeks earlier. Measured
  # live: 3 of the first 45 stamps. So the counterpart is consulted BEFORE the
  # caller, published-fallback — the same two steps `Tasks.ChangeGuards`'
  # `resolve_lifecycle_was/4` and `resolve_close_reason_was/4` take, through
  # the same scoped opts.
  #
  # Its `created_by` is what an update restores, whatever that value is: the
  # ORIGINAL filer on an attributed row, and `nil` on a LEGACY one — so a
  # legacy row's twin stays honestly ABSENT rather than carrying a marker. That
  # is what the invariant above already promises ("the ABSENCE of the key is
  # itself the greppable signal"): a sentinel would hide exactly the rows
  # `content.created_by is null` is meant to find.
  defp resolved_created_by(nil = _prev_doc, doc_id, dataset, opts) do
    case published_counterpart(doc_id, dataset, opts) do
      %Document{content: content} -> Map.get(content || %{}, "created_by")
      nil -> caller_creator_stamp(opts)
    end
  end

  defp resolved_created_by(_prev_doc, _doc_id, _dataset, _opts), do: nil

  # The bare (published) id of a `drafts.`-prefixed write target, if a row
  # lives there. `nil` for a genuine birth — no counterpart, nothing to
  # restore — which is the only case that reaches the caller stamp.
  defp published_counterpart(doc_id, dataset, opts) do
    with id when is_binary(id) <- doc_id,
         pid when pid != "" and pid != id <- DraftId.published_id(id),
         {:ok, %Document{} = published} <- Content.get_document(pid, "task", dataset, opts) do
      published
    else
      _ -> nil
    end
  end

  defp caller_creator_stamp(opts) do
    case Barkpark.Content.CallerContext.actor_stamp_from_opts(opts) do
      %{actor_id: id, actor_kind: kind, actor_label: label} when is_binary(id) ->
        base = %{
          "kind" => kind,
          "id" => id,
          "at" => DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
        }

        if is_binary(label), do: Map.put(base, "label", label), else: base

      _ ->
        nil
    end
  end

  # Writes back under whichever `content` key the attrs already used (internal
  # callers build atom-keyed attrs; the HTTP doors build string-keyed ones), and
  # deletes BOTH spellings of the key first so a body cannot smuggle one in
  # under the other.
  defp put_created_by(attrs, stamp) when is_map(attrs) do
    {key, content} =
      cond do
        is_map(Map.get(attrs, "content")) -> {"content", Map.get(attrs, "content")}
        is_map(Map.get(attrs, :content)) -> {:content, Map.get(attrs, :content)}
        true -> {nil, nil}
      end

    cond do
      # No content map to stamp into. A task birth always carries one; the
      # shapes that do not are the legacy/flat ones `from_envelope/1` already
      # refuses downstream, and manufacturing a `content` map here would
      # CLOBBER a non-map `content` field on the way to that refusal.
      is_nil(key) ->
        attrs

      true ->
        cleaned = content |> Map.delete("created_by") |> Map.delete(:created_by)
        content = if is_nil(stamp), do: cleaned, else: Map.put(cleaned, "created_by", stamp)
        Map.put(attrs, key, content)
    end
  end

  defp put_created_by(attrs, _stamp), do: attrs

  # THE ELEMENT-TYPE FLOOR ON THE WRITE PATH (task-f8c7b0387f50534e).
  #
  # `Render.render_blocks/2` guards the LIST (`when is_list(blocks)`) and then
  # maps `render_block/2` — which guards the ELEMENT (`when is_map(block)`) —
  # over it, with nothing in between. A create carrying
  # `{"body":{"blocks":["notamap"]}}` therefore cleared the list guard and
  # raised FunctionClauseError from inside the write projection:
  #
  #   mutate_controller → Mutations.apply_one → Writer.create_document
  #     → scaffold_expectation → Projection.project/4 (projection.ex, "body")
  #     → Projection.project_body/2 → Render.render_blocks/2 → render_block/2 ✗
  #
  # The transaction rolled back correctly, so no bad data landed — but the
  # caller got a 500 with an HTML debug page instead of the §9 JSON envelope,
  # with no `request_id` to correlate.
  #
  # WHY HERE AND NOT AT `render_blocks/2`. A guard clause on the renderer can
  # only DROP or coerce the element; it cannot tell the caller their request was
  # malformed, and the row asks for a 400 envelope. This is the first step of
  # both writer doors (`create_document/4` — which the whole create family
  # funnels through — and `upsert_document/4`), i.e. immediately after
  # `from_envelope/1` and BEFORE the scaffold, the id backfill, the normalizer
  # and the projection, so the refusal is side-effect-free and the renderer is
  # never reached with an input it has no clause for.
  #
  # SCOPE. Only the keys whose value the write path actually projects as a block
  # list are inspected — `content["blocks"]`, the body region in either of its
  # two shapes (`Projection.read_blocks/1`'s `%{"blocks" => […]}` and bare-list
  # forms), and any OTHER content value shaped `%{"blocks" => [...]}` (a schema
  # whose Expectation names its region something other than "body";
  # `Synthesis.scaffold/4` reads `values[region]`). A plain array FIELD — the
  # `"slug": ["a","b"]` shape that writes 200 today — is never a block list and
  # is deliberately not touched.
  defp refuse_non_map_block_elements(attrs, opts) do
    case Map.get(attrs, "content") do
      content when is_map(content) ->
        content =
          if declared_blocks_field?(attrs, opts), do: Map.delete(content, "blocks"), else: content

        Enum.reduce_while(content, :ok, fn {key, value}, :ok ->
          case validate_content_block_root(key, value) do
            :ok -> {:cont, :ok}
            error -> {:halt, error}
          end
        end)

      _ ->
        :ok
    end
  end

  # `content["blocks"]` and a bare-list body are block lists by name; any map
  # carrying a `"blocks"` list is a body-region shape whatever its key is called.
  defp validate_content_block_root("blocks", value) when is_list(value),
    do: BlockOps.validate_block_elements(value)

  defp validate_content_block_root("body", value) when is_list(value),
    do: BlockOps.validate_block_elements(value)

  defp validate_content_block_root(_key, %{"blocks" => blocks}) when is_list(blocks),
    do: BlockOps.validate_block_elements(blocks)

  defp validate_content_block_root(_key, _value), do: :ok

  # task-380edc7a76a18cb0 — `content["blocks"]` is the PortableDoc block list
  # (ids, projected body and preview, block-element checks) on every type
  # EXCEPT one whose schema declares its own top-level `blocks` field as an
  # ORDINARY array: an arrayOf/array whose members are not PortableDoc (a
  # Sanity page builder's, say). There it is that field's value, stored as
  # sent. Keyed on the content key alone, a `fieldTypes` doc with such a field
  # gained an `id` per item, and a `body` and `preview` it does not declare. A
  # `blocks` field declared as the PortableDoc or paper body (`editor:
  # "blocks"`, a portableDocument/paper/richText member) keeps the block model,
  # as does a type with no `blocks` field and a schemaless document. Asked only
  # when the write carries a blocks list. The schema is resolved with the
  # door's own `opts`, passed explicitly, the way `schema_declares_status?/3`
  # reads it (tenant → workspace → global), so no scope or tenancy step moves.
  defp declared_blocks_field?(attrs, opts) do
    with %{"blocks" => blocks} when is_list(blocks) <- Map.get(attrs, "content"),
         type when is_binary(type) <- Map.get(attrs, "type"),
         dataset when is_binary(dataset) <- Map.get(attrs, "dataset"),
         {:ok, schema} <- Content.resolve_schema(type, dataset, opts) do
      declares_blocks?(schema)
    else
      _ -> false
    end
  end

  defp declares_blocks?(%{fields: fields}) when is_list(fields) do
    Enum.any?(fields, fn field ->
      field = field_map(field)
      field["name"] == "blocks" and ordinary_array?(field)
    end)
  end

  defp declares_blocks?(_schema), do: false

  @portable_doc_members ~w(portableDocument paper richText)

  defp ordinary_array?(field) do
    field["type"] in ["arrayOf", "array"] and not FieldVocabulary.blocks_field?(field) and
      not Enum.any?(member_types(field["of"]), &(&1 in @portable_doc_members))
  end

  # `of` is one member (`%{"type" => …}`), a list of them, or named members
  # (`%{name => %{"type" => …}}`).
  defp member_types(of) when is_list(of), do: Enum.flat_map(of, &member_types/1)

  defp member_types(of) when is_map(of) do
    case field_map(of) do
      %{"type" => type} -> [type]
      named -> named |> Map.values() |> Enum.filter(&is_map/1) |> Enum.flat_map(&member_types/1)
    end
  end

  defp member_types(type) when is_binary(type), do: [type]
  defp member_types(_of), do: []

  defp field_map(%{raw: raw}) when is_map(raw), do: field_map(raw)
  defp field_map(%_{} = struct), do: struct |> Map.from_struct() |> field_map()

  defp field_map(map) when is_map(map),
    do: Map.new(map, fn {k, v} -> {if(is_atom(k), do: Atom.to_string(k), else: k), v} end)

  defp field_map(_other), do: %{}

  # R2 chokepoint (id-less backfill). When a document write carries a
  # `content["blocks"]` LIST, route it through the canonical
  # `BlockOps.ensure_persisted_block_ids/1` so every addressable block has a
  # stable, unique id before storage while an optional absent tabs-row id stays
  # absent — the exact contract the paper upsert path already enforces. A write
  # whose content has no "blocks" key (a legacy flat field-map save) is returned
  # untouched. Additive (a present non-blank id is preserved byte-identical) and
  # idempotent (re-running over an id-bearing list writes nothing new), so this
  # never changes content beyond filling absent/blank ids on addressable blocks.
  defp maybe_ensure_block_ids(attrs, opts) do
    content = Map.get(attrs, "content")

    case content && Map.get(content, "blocks") do
      blocks when is_list(blocks) ->
        if declared_blocks_field?(attrs, opts),
          do: attrs,
          else: ensure_block_ids(attrs, content, blocks)

      _ ->
        attrs
    end
  end

  # Two normalizers at the SAME chokepoint: persisted-id normalization fills id-less
  # blocks; `normalize_list_items` coerces legacy flat-STRING list items to
  # the canonical inline-array shape (the obsidian list-item-crash fix). Both
  # additive + idempotent + render-preserving, so a write of a clean
  # (id-bearing, canonical-item) block list passes through byte-identical.
  defp ensure_block_ids(attrs, content, blocks) do
    new_blocks =
      blocks
      |> BlockOps.ensure_persisted_block_ids()
      |> BlockOps.normalize_render_shapes()

    Map.put(attrs, "content", Map.put(content, "blocks", new_blocks))
  end

  # Re-project content[fieldName]/content["body"] from content["blocks"] when a
  # whole-document write carries a block list (Exp-P3.1 — generalizes the
  # paper-path project-on-write to the document path). A write whose content has
  # no "blocks" key is returned untouched, so legacy field-map saves are
  # unaffected and projection remains the SOLE writer of the projected keys.
  defp maybe_project_document_content(attrs, dataset, opts) do
    content = Map.get(attrs, "content")

    case content && Map.get(content, "blocks") do
      blocks when is_list(blocks) ->
        if declared_blocks_field?(attrs, opts),
          do: attrs,
          else: project_document_content(attrs, content, blocks, dataset)

      _ ->
        attrs
    end
  end

  defp project_document_content(attrs, content, blocks, dataset) do
    projected =
      Projection.project(content, blocks, doc_render_opts(dataset, Map.get(attrs, "type"), attrs))

    Map.put(attrs, "content", projected)
  end

  # render_opts for the document projection paths, carrying the :preview sub-map
  # so Projection.project derives content["preview"] on a block-bearing whole-doc
  # write. doc_type is the raw type; the media resolver is bound to the write's
  # tenancy scope, which this module DECLARES as `:media_scope` — the projection
  # layer binds the closure (`Projection.bind_media_resolver/1`), so the kernel
  # never names `Barkpark.Preview` (task-1e93b1d801ff4696, edge 1).
  # A paper (unusual on this generic path) also gets its reader
  # url; other doctypes leave manifest["url"] nil. Render.render_blocks ignores
  # the extra key, so body_html is byte-unchanged. The row title is only the
  # preview's final fallback; content["title"] and a role:title block remain
  # stronger inside Preview.project/3.
  defp doc_render_opts(dataset, type, attrs) do
    scope = [
      workspace_id: Map.get(attrs, "workspace_id"),
      project_id: Map.get(attrs, "project_id")
    ]

    preview =
      %{
        media_scope: scope,
        doc_type: type,
        title: Map.get(attrs, "title")
      }
      |> maybe_put_preview_url(type, attrs)

    # :style :article — task-605ba8bfbd54c871. This map used to carry NO :style,
    # so `Render.render_block/2`'s `Map.get(opts, :style, :email)` decided, and
    # the canonical `content["body"]["html"]` stored on EVERY document written
    # through this path was EMAIL html — the surface that inlines mail-client
    # typography on every element because mail clients strip stylesheets. The
    # row's census found ZERO readers that want that: the Studio editor source
    # textarea (forms.ex classic_form_value/1) and the v1 read envelope both
    # want neutral html, search subtracts the key entirely, and the one consumer
    # that genuinely wants inline email html — bulldocs_email_controller.ex —
    # passes `style: :email` itself and re-renders from blocks. So the write
    # path now NAMES its surface: :article, whose `<p>` is bare by contract
    # (`.bp-paper-surface` owns body typography). Only documents written after
    # this change move; existing rows re-project by attrition on their next
    # blocks write. The renderer's four :email defaults, labels.ex's non-article
    # fallback and the two style-less mix backfills are a filed follow-on.
    Labels.render_opts(dataset, scope)
    |> Map.put(:preview, preview)
    |> Map.put(:style, :article)
  end

  defp maybe_put_preview_url(preview, "paper", %{"doc_id" => doc_id}) when is_binary(doc_id) do
    case DraftId.published_id(doc_id) do
      slug when slug != "" -> Map.put(preview, :url, "/papers/#{slug}")
      _ -> preview
    end
  end

  defp maybe_put_preview_url(preview, _type, _attrs), do: preview

  # Field-encryption write chokepoint (Phase 2, core-auth). Replaces each
  # `encrypted: true` schema field's value in `content` with a ciphertext
  # envelope so plaintext never persists. A write with no content map, or whose
  # type has no encrypted field, passes through byte-identical (additive +
  # idempotent — see `Barkpark.Content.Encryption`). Called immediately before
  # every `Document.changeset` in both create and upsert.
  # `doc_id` is the id of the row being written (the existing row on an update):
  # new seals bind to it (owner ruling #18 bind half, task-7cdf86a62a1d8c08).
  defp maybe_encrypt_marked_fields(attrs, type, dataset, doc_id)
       when is_binary(type) and is_binary(dataset) do
    case Map.get(attrs, "content") do
      content when is_map(content) ->
        # HIGH-3 (red-team): FAIL CLOSED. `encrypt_marked/3` now returns
        # `{:error, {:encryption_failed, …}}` when a marked-encrypted field cannot
        # be sealed; we surface it so create/upsert REJECT the write (422-class)
        # instead of persisting plaintext-at-rest.
        # Attribute the DEK to the document's workspace (charter D51-D54). The
        # scope-resolution (`WriteScope.put_scope_attrs`) has already stamped
        # `attrs["workspace_id"]` with the value the `Document.changeset` will
        # persist, so the encrypt-time workspace equals the stored one — a later
        # `reveal_fields` resolves the same (workspace_id, scope) DEK. `nil` (an
        # unscoped write) → the NULL-workspace DEK.
        # The same stamped scope also picks the SCHEMA, so the type resolves
        # in the document's own workspace, never Default's.
        # Owner ruling #21: the body may not bind a field the schema keeps
        # private (`BoundFieldGuard`) — checked on the same stamped scope.
        with :ok <-
               Barkpark.Content.BoundFieldGuard.check(
                 content,
                 type,
                 dataset,
                 stamped_scope(attrs)
               ) do
          case Encryption.encrypt_marked(content, type, dataset, stamped_scope(attrs),
                 doc_id: doc_id
               ) do
            {:ok, encrypted} -> {:ok, Map.put(attrs, "content", encrypted)}
            {:error, _} = err -> err
          end
        end

      _ ->
        {:ok, attrs}
    end
  end

  # A nil/non-binary `type` or `dataset` never reaches here as a write that could
  # persist an encrypted-marked field as plaintext: the upstream owner-scope
  # resolution (`WriteScope.put_scope_attrs` → `owner_scoped?` → `get_schema`)
  # already fails closed on a non-binary dataset, and the mutate route's
  # `:dataset` is a path param (always binary). So this is a plain no-op.
  defp maybe_encrypt_marked_fields(attrs, _type, _dataset, _doc_id), do: {:ok, attrs}

  # ── Envelope coercion + id/rev generation ─────────────────────────────────

  @reserved_in ~w(_id _type _rev _draft _publishedId _createdAt _updatedAt doc_id type dataset rev title status content)
  @derived_on_read ~w(_draft _publishedId _createdAt _updatedAt)

  @doc false
  def from_envelope(attrs, own_status? \\ false) do
    cond do
      # Legacy shape: honor a Sanity "_id" with no "doc_id"; drop what a read derives.
      Map.has_key?(attrs, "content") and is_map(Map.get(attrs, "content")) ->
        attrs = Map.update!(attrs, "content", &Map.drop(&1, @derived_on_read))

        case {Map.get(attrs, "doc_id"), Map.get(attrs, "_id")} do
          {nil, id} when is_binary(id) and id != "" -> Map.put(attrs, "doc_id", id)
          _ -> attrs
        end

      true ->
        id = Map.get(attrs, "_id") || Map.get(attrs, "doc_id")
        title = Map.get(attrs, "title")

        # [own-status-field] When the TYPE declares its own `status` field, the
        # key stops being an envelope key for this write: it is not lifted (the
        # lifecycle takes its default) and it is not dropped from the fold, so
        # it lands in `content` like every other declared field.
        {status, reserved} =
          if own_status? do
            {"draft", @reserved_in -- ["status"]}
          else
            {Map.get(attrs, "status", "draft"), @reserved_in}
          end

        content = attrs |> Map.drop(reserved) |> keep_own_content_field(attrs)

        %{
          "doc_id" => id,
          "title" => title,
          "status" => status,
          "content" => content
        }
    end
  end

  # [own-content-field] gh-6291: a flat document's OWN field named `content`
  # was dropped, silently, from its own content.
  #
  # `@reserved_in` is the flat branch's FOLD-EXCLUSION list, and it is wider
  # than the set of keys this branch actually consumes. Audited key by key
  # against what `Envelope.render/3` emits back (envelope.ex — its reserved set
  # is the SEVEN `_`-prefixed keys, not these thirteen):
  #
  #   _id, doc_id            → consumed into `doc_id`, re-emitted as `_id`.
  #   _type, type            → the route's `:type` wins; re-emitted as `_type`.
  #   dataset                → the route's path segment wins.
  #   _rev, rev              → server-generated; re-emitted as `_rev`.
  #   _draft, _publishedId,
  #   _createdAt, _updatedAt → derived on read; never caller data.
  #   title                  → lifted to the column AND re-emitted by
  #                            `render/3` as "title", so it ROUND-TRIPS. Not
  #                            loss; do not "fix" it.
  #   status                 → lifted to the column but NEVER re-emitted. That
  #                            one is a real collision, handled by
  #                            `refuse_colliding_status/1` below, not here.
  #   content                → consumed by NOTHING on this branch. The branch is
  #                            DEFINED by `content` not being a map, so there is
  #                            no envelope to consume it. Dropping it was pure
  #                            loss with no beneficiary.
  #
  # So `content` is folded back in, exactly like every other non-reserved key.
  # WHY THIS IS NOT THE FOLD THE [collide-refusal] BLOCK FORBIDS: that refusal
  # protects the CONTENT-PRESENT branch, where `Content.Mutations`'
  # `incoming_content/1` sees only the nested map and is BLIND to flat siblings.
  # Here there is no nested map — `incoming_content/1` resolves through this
  # SAME function and therefore sees everything folded, which is precisely why
  # mutate_controller_test's "the FLAT Sanity envelope is not an escape" passes.
  # Folding one more key into a map the guard already reads adds no bypass.
  #
  # `@reserved_in` itself is left ALONE: `@collide_exempt` is derived from it,
  # and on the mixed branch `content` IS the envelope key and must stay exempt
  # there. The narrowing belongs to this branch only.
  #
  # An explicit `"content": null` is treated as "no value supplied" (the same
  # reading `Map.get/2` gives it everywhere else here), so it is not folded —
  # an internal caller that builds attrs with a nil content key keeps today's
  # shape rather than gaining a `%{"content" => nil}` entry.
  defp keep_own_content_field(folded, attrs) do
    case Map.fetch(attrs, "content") do
      {:ok, nil} -> folded
      {:ok, value} -> Map.put(folded, "content", value)
      :error -> folded
    end
  end

  # [collide-refusal] The mixed-shape data loss (Gyldendal field report #3).
  #
  # `from_envelope/1` above has exactly two behaviours, and the branch it takes
  # is decided by ONE test: "is there a map under the key `content`". On the
  # flat branch every non-reserved top-level key is folded into `content`. On
  # the content-present branch attrs pass through UNCHANGED — and then
  # `Document.changeset/2`'s `cast/3` whitelist (12 column names) silently
  # discards every top-level key that is not a column. Nobody wrote a line that
  # says "discard this"; the write answered 200 with the fields gone.
  #
  # THE TRIGGER IS A FIELD-NAME COLLISION, NOT A MALFORMED REQUEST. A purely
  # flat document whose own editorial field happens to be named `content` — a
  # Norwegian localized body, `content: %{"nb" => "brodtekst"}` — takes the
  # legacy-envelope branch without ever intending to use the legacy envelope,
  # and loses `slug`, `publishedAt`, `authorRef`. A bulk migration is safe until
  # ONE document type names a field `content`; then that type, and only that
  # type, loses everything else, silently, at scale.
  #
  # WHY THIS REFUSES AND MUST NEVER FOLD — do not "improve" this into a merge.
  # `Content.Mutations.incoming_content/1` (mutations.ex, the ledger
  # close-bypass guard) resolves the payload through this SAME
  # `from_envelope/1`. On a mixed shape it therefore sees only the nested
  # `content` map and is BLIND to flat siblings. That is safe today ONLY
  # because the cast strip stops those siblings landing. Folding orphan keys
  # into `content` would let a flat `lifecycle_status: "done"` beside a content
  # map land while `incoming_content` never saw it — a task-lifecycle bypass.
  # Refuse; do not fold.
  #
  # Loud, not advisory: a warning in a bulk migration is precisely how the
  # field report happened. The refusal names EVERY discarded key, taken at the
  # line that would have thrown them away, so the caller can fix the payload in
  # one pass. `_id` stays exempt — `from_envelope/1` legitimately consumes it
  # into `doc_id` — as does every other member of `@reserved_in`.
  #
  # Only string keys are considered: `@reserved_in` is a string list and the
  # HTTP/envelope shape this guards is always string-keyed. Internal callers
  # that build atom-keyed attrs are out of scope for this refusal (all of them
  # pass reserved keys only).
  #
  # `ifMatch` / `ifRevisionID` ride on the mutation payload as OPTIMISTIC-LOCK
  # CONTROL, not as document data — `Content.Mutations.if_rev/1` reads them off
  # the same map before handing it here — so they are exempt alongside
  # `@reserved_in`. They are exempt HERE only; adding them to `@reserved_in`
  # would change what `from_envelope/1` folds on the flat branch, which is a
  # different question and not this refusal's to answer.
  # The SCOPE COLUMNS. These are cast by `Document.changeset/2` exactly like
  # `title` and `status`, so they are NOT discarded on the content-present
  # branch — they land. Refusing them was a FALSE POSITIVE with teeth: it broke
  # `Content.put_scope_attrs/…`'s own callers, which pass a content map plus a
  # top-level `workspace_id`, and it was invisible to this slice's four gate
  # files. `@reserved_in` is `from_envelope/1`'s FOLD list, not the column
  # whitelist; the refusal must be keyed on the whitelist, because "would be
  # silently discarded" is precisely a statement about `cast/3`.
  #
  # Kept as its own list rather than folded into `@reserved_in`: adding them
  # there would change what the FLAT branch folds into `content`, which is a
  # different question (see the note on ifMatch/ifRevisionID above).
  @document_columns ~w(workspace_id project_id dataset_id owner_id)

  @collide_exempt @reserved_in ++ ~w(ifMatch ifRevisionID) ++ @document_columns

  # [bare-id-refusal] task-eeaf3a622b6c74c7: a top-level `id` is NOT an address
  # on this door, and until now it was not an error either.
  #
  # The create family reads its address as `attrs["_id"] || attrs["doc_id"]`
  # (mutations.ex `apply_one/3`) and `@reserved_in` lists neither `id` nor any
  # other unknown flat key — so `from_envelope/1`'s flat branch folded a bare
  # `id` INTO content as an ordinary field while `generate_id/1` minted the row
  # a DIFFERENT address. The write then reported success twice over (a 200, a
  # rev, an `id` that reads back inside content) while the row lived somewhere
  # the caller could not name, and the caller's own follow-up read of the id it
  # chose answered `not_found`. The CLI refuses this client-side since #16432;
  # every other door (raw HTTP mutate, MCP, LiveView) reached the fold.
  #
  # DECISION — refuse, do not alias. Aliasing `id` onto `_id` would INVENT an
  # address for a caller who may have meant a content field, and would silently
  # re-home documents that today store an `id` field and read it back. This
  # envelope's address key is `_id`; the refusal says so, in the same words the
  # CLI already uses ("is not the document id here"), so the two doors teach one
  # rule. Unknown NON-reserved keys are untouched: folding them into content is
  # the flat envelope's whole job.
  #
  # NOT the legacy `POST /api/documents/:type` door: `LegacyController.do_create/4`
  # reads `attrs["id"]` AS the address and drops it from content before calling
  # `upsert_document/4`, so a bare `id` is unambiguous there and never reaches
  # this guard.
  @doc false
  def refuse_bare_id(attrs, door)

  def refuse_bare_id(%{} = attrs, :create) do
    if Map.has_key?(attrs, "id") do
      {:error,
       bare_id_changeset(
         "`id` is not the document id here — this envelope keys the document as `_id`, " <>
           "and a bare top-level `id` is folded INTO content as an ordinary field while the " <>
           "row gets a GENERATED id. Send `_id` to choose the address, or move `id` inside a " <>
           "`content` map if you really meant a content field named `id`."
       )}
    else
      :ok
    end
  end

  # A patch addresses the document by the op's own `id`, and `set` /
  # `setIfMissing` fields are shallow-merged into content — so NEITHER `id` nor
  # `_id` is addressable there. `_id` was silently DROPPED (it is in the patch
  # arm's `protected` list) and `id` was silently STORED; both moved nothing and
  # both said nothing. `unset` is deliberately not guarded: `unset: ["id"]` is
  # how a caller removes a junk key an unpatched writer already stored.
  def refuse_bare_id(%{} = fields, :patch) do
    case Enum.filter(~w(id _id), &Map.has_key?(fields, &1)) do
      [] ->
        :ok

      [key | _] ->
        {:error,
         bare_id_changeset(
           "`#{key}` is not the document id here — a patch addresses the document by the op's " <>
             "own `id`, and `set`/`setIfMissing` fields are merged INTO content, so `#{key}` " <>
             "would move nothing. Drop it (a create/createOrReplace carrying a nested `content` " <>
             "map is the way to store a content field named `#{key}`); `unset: [\"#{key}\"]` " <>
             "deletes such a key if an older writer already stored one."
         )}
    end
  end

  # Malformed op payloads (a non-map `setIfMissing`, say) are ignored rather
  # than fatal everywhere else in this path; keep that.
  def refuse_bare_id(_attrs, _door), do: :ok

  # task-078175e759f71b73 — Sanity's Content Releases id convention,
  # `versions.<releaseId>.<documentId>`, has no analog here: there is no
  # release/version-set entity to resolve it against. `DraftId.draft_id/1`
  # would otherwise prepend "drafts." onto the WHOLE string unmodified,
  # storing `drafts.versions.r1.post-02` as an ordinary document — an
  # address nobody asked for and nothing resolves back to the release or
  # the real document id. Checked on the RAW caller-supplied id (before
  # `DraftId.draft_id/1` prefixes it) and after stripping any `drafts.`
  # prefix the caller already sent, so `versions.r1.post-02` and
  # `drafts.versions.r1.post-02` are refused identically. Named-code error
  # (not the generic `unknown_fields` shape `refuse_bare_id` above uses):
  # see `Errors.build/1`'s `versions_id_not_supported` clause.
  @doc false
  def refuse_versions_id(attrs) do
    # Checked BEFORE `from_envelope/2` runs (that call sits inside
    # `do_create_document_from_attrs/4`, after every gate in the `with`
    # chain `admitted_create_document/4` runs first) — so a caller's
    # Sanity-style `"_id"` has not been promoted to `"doc_id"` yet. Read
    # both, `doc_id` first, matching `from_envelope/2`'s own precedence for
    # the shape it is about to apply.
    id =
      Map.get(attrs, "doc_id") || Map.get(attrs, :doc_id) ||
        Map.get(attrs, "_id") || Map.get(attrs, :_id)

    case id do
      id when is_binary(id) ->
        if String.starts_with?(DraftId.published_id(id), "versions.") do
          {:error, {:versions_id_not_supported, id}}
        else
          :ok
        end

      _ ->
        :ok
    end
  end

  # Same `validation_failed` / `unknown_fields` envelope the orphan-key refusal
  # uses, so a machine consumer keys on one field for both routing refusals.
  defp bare_id_changeset(message) do
    %Document{}
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.add_error(:unknown_fields, message)
  end

  defp refuse_orphan_top_level_keys(%{} = attrs) do
    if is_map(Map.get(attrs, "content")) do
      case attrs
           |> Map.drop(@collide_exempt)
           |> Map.keys()
           |> Enum.filter(&is_binary/1)
           |> Enum.sort() do
        [] -> :ok
        orphans -> {:error, orphan_keys_changeset(orphans)}
      end
    else
      :ok
    end
  end

  defp refuse_orphan_top_level_keys(_attrs), do: :ok

  # Surfaced as the canonical `validation_failed` 422 envelope
  # (`Content.Errors` already maps `{:error, %Ecto.Changeset{}}` there), keyed
  # under `unknown_fields` so a machine consumer keys on one field and a human
  # reads the names. A dedicated error code would mean a new `@hints` member
  # and an OpenAPI regeneration for a refusal that IS a validation failure.
  defp orphan_keys_changeset(orphans) do
    %Document{}
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.add_error(
      :unknown_fields,
      "top-level keys %{fields} are not document columns and would be silently " <>
        "discarded because this payload also carries a `content` map. Move them " <>
        "INSIDE `content`, or drop the `content` key so the flat envelope folds " <>
        "them for you. (A document whose own field is named `content` takes the " <>
        "legacy-envelope branch — rename that field or nest the whole document.)",
      fields: Enum.join(orphans, ", ")
    )
  end

  # [status-collision] gh-6292: a flat document's OWN field named `status` is
  # not storable, and the error the caller got never said so.
  #
  # `status` is the one member of `@reserved_in` that the flat branch CONSUMES
  # without ever giving back: it is lifted into the lifecycle column, and
  # `Envelope.render/3` does not re-emit it (its reserved set is the seven
  # `_`-prefixed keys; `title` is re-emitted, `status` is not). So a caller
  # whose document type has its own `status` field — an order, a subscription,
  # a stock record — hits one of two outcomes, and BOTH are bad reports:
  #
  #   1. A value outside the lifecycle vocabulary (`"in_stock"`) reaches
  #      `Document.changeset/2`'s `validate_inclusion` and comes back as
  #      `status: ["is invalid"]`. True, and useless: it blames the caller's own
  #      field without ever saying that the name is what collided, so there is
  #      nothing to act on. THAT is what this refusal replaces — same 422
  #      `validation_failed`, same `status` key, a message that names the
  #      collision and the way out.
  #
  #   2. A value that HAPPENS to be in the vocabulary (`"archived"`,
  #      `"completed"`, `"active"`) is accepted, rewrites the document's
  #      LIFECYCLE state, and the caller's field is gone from content. Silent.
  #      This refusal cannot catch that one: a flat `"status": "archived"` is
  #      byte-identical whether the caller meant the envelope or their own
  #      field, and refusing it would break the documented flat envelope
  #      (writer_test pins `"status" => "published"` → the status column).
  #      Resolving it needs a contract change (a `_status` envelope key, or
  #      consulting the type's schema for a declared `status` field), which is
  #      a different blast radius — filed, not smuggled in here.
  #
  # Guarded on the FLAT branch only: with a `content` map present, `status` is
  # unambiguously the envelope's and the caller's own field lives inside the
  # map, where nothing collides.
  defp refuse_colliding_status(%{} = attrs) do
    cond do
      is_map(Map.get(attrs, "content")) -> :ok
      not Map.has_key?(attrs, "status") -> :ok
      Map.get(attrs, "status") in Document.statuses() -> :ok
      true -> {:error, colliding_status_changeset(Map.get(attrs, "status"))}
    end
  end

  defp refuse_colliding_status(_attrs), do: :ok

  # [own-status-field] gfr-w1-flat-status-enum-valid-collision: the residue the
  # refusal above could not reach, and why it is answered from the SCHEMA.
  #
  # `refuse_colliding_status/1` can only see the VALUE, and a flat
  # `"status": "archived"` is byte-identical whether the caller meant the
  # envelope's lifecycle key or their own order/subscription/stock field. On the
  # value alone the two are indistinguishable, so the previous behaviour picked
  # one silently: `archived | completed | active | planning` were written as the
  # DOCUMENT's lifecycle state and the caller's field vanished from `content`,
  # HTTP 200, no error. (`published` was additionally coerced to `draft` by the
  # draft-prefix rule in `create_document/4`, so that one lost the value too.)
  #
  # THE SCHEMA IS THE ONLY PLACE THE INTENT IS WRITTEN DOWN, and it is written
  # down BEFORE the write: a type that declares a `status` field has said, in
  # its own definition, that `status` is one of its fields. So this asks it. The
  # rejected alternative was a `_status` envelope key: it resolves the ambiguity
  # too, but it makes the FLAT envelope's documented `status` (pinned by
  # `writer_test`'s "coerces flat Sanity-style envelope") a breaking change for
  # every caller that ever used it, and it asks the caller to know a Barkpark
  # spelling that no Sanity client emits. A Sanity-style client sends the
  # document's own fields flat and expects `_`-prefixed keys to be the system's;
  # a plain `status` on a type whose schema declares `status` is, to that
  # client, unambiguously its own field.
  #
  # BACKWARD COMPATIBILITY, stated: this changes NOTHING for a type that does
  # not declare a `status` field — the flat envelope's lifecycle `status` keeps
  # lifting exactly as documented, and the off-vocabulary refusal keeps firing.
  # The only behaviour that moves belongs to types that declare the field, and
  # for those the previous behaviour was silent data loss, so there is no
  # working caller to migrate: nobody was reading back a value that was never
  # stored. The `writer_test` pins call `from_envelope/1`, whose default is the
  # legacy reading, so they pass unchanged.
  #
  # COST, AND WHERE THE QUESTION IS ASKED. One `get_schema` read, and only when
  # the flat branch is taken AND a top-level `status` key is present. It is
  # asked AFTER `refuse_colliding_status/1`, never before, so it can only ever
  # be reached by a write that was already going to SUCCEED — the branch that
  # was silently losing data. That ordering is deliberate: `writer_test`'s
  # collision cases run with no sandbox at all, on the stated property that the
  # refusal "fires before any Repo access", and moving the read ahead of it
  # would have made a refusal cost a query.
  #
  # THE RESIDUAL, NAMED. Because the refusal runs first, an OFF-vocabulary flat
  # `status` (`"in_stock"`) is still refused on a declaring type — the schema is
  # never consulted for it. That is not the defect this row is about: the caller
  # gets a 422 that NAMES the collision and tells them to nest the document, so
  # nothing is lost and there is something to act on. The defect was the SILENT
  # branch, where a lifecycle word was accepted, rewrote the row's lifecycle and
  # dropped the field with a 200. Making the off-vocabulary arm schema-aware too
  # means a Repo read on a refusal path, which is a different trade and a
  # different row.
  #
  # A missing schema, a non-list `fields`, or any error reads as NOT DECLARED,
  # which is today's behaviour: this predicate can only ever move a write from
  # the lossy reading to the lossless one.
  defp declared_status_field?(type, attrs, dataset, opts)
       when is_binary(type) and is_binary(dataset) and is_map(attrs) do
    cond do
      is_map(Map.get(attrs, "content")) -> false
      not Map.has_key?(attrs, "status") -> false
      true -> schema_declares_status?(type, dataset, opts)
    end
  end

  defp declared_status_field?(_type, _attrs, _dataset, _opts), do: false

  # `resolve_schema/3`, not the raw `get_schema/3`: a type declared GLOBALLY
  # (`workspace_id: nil`) must answer the same way for a tenant-scoped write as
  # for an unscoped one, or the same document would keep its `status` field in
  # one workspace and lose it in another. The two-step resolver is the lookup
  # that walks tenant → workspace → global.
  # Public (`@doc false`) because the PATCH door needs the SAME question, and
  # a second copy of it in `Content.Mutations` is how the two doors drift apart
  # — task-949bee3f1fb1d304 exists precisely because #17346 taught one door to
  # ask and left the other one guessing.
  @doc false
  def schema_declares_status?(type, dataset, opts) do
    case Content.resolve_schema(type, dataset, opts) do
      {:ok, %{fields: fields}} when is_list(fields) ->
        Enum.any?(fields, fn
          f when is_map(f) -> Map.get(f, "name") == "status" or Map.get(f, :name) == "status"
          _ -> false
        end)

      _ ->
        false
    end
  end

  # Same envelope as the orphan-key refusal: `Content.Errors` already maps
  # `{:error, %Ecto.Changeset{}}` to the canonical 422 `validation_failed`, and
  # the error is keyed `:status` — the SAME key `validate_inclusion` would have
  # used — so a machine consumer that already branches on `status` keeps
  # working and only the human-readable message improves. No new error code, no
  # OpenAPI regeneration.
  defp colliding_status_changeset(value) do
    %Document{}
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.add_error(
      :status,
      "%{value} is not a document lifecycle status (one of %{allowed}). In a FLAT " <>
        "envelope the top-level `status` key is reserved for the document's lifecycle " <>
        "and is never read back as content, so a field of your own named `status` " <>
        "cannot be stored from this shape. Nest the whole document under a `content` " <>
        "map — inside it, `status` is an ordinary field and collides with nothing.",
      value: inspect(value),
      allowed: Enum.join(Document.statuses(), ", ")
    )
  end

  # [ifmatch-unfenced-update] Rev-fenced UPDATE — the write-path mirror of
  # lifecycle's `fenced_delete/1`. The mutation spine (`Content.Mutations`)
  # validates `ifMatch`/`ifRevisionID` against the row it READ, then calls
  # create/upsert whose UPDATE branch would otherwise issue a plain
  # `UPDATE … WHERE id = pk` (last-write-wins). A concurrent write committing in
  # the window between that guard read and this write would be CLOBBERED despite
  # the client's precondition — a lost update. When the caller threaded the
  # asserted rev through `opts[:if_rev]`, fence the UPDATE on it: the write lands
  # only if the row's rev is STILL what the client asserted; otherwise 0 rows
  # change and we surface the SAME `{:rev_mismatch, …}` (→ 412 precondition_failed)
  # that the delete fence already returns. With NO `:if_rev` (the client sent no
  # ifMatch) the original unfenced last-write-wins `Repo.update` is unchanged.
  defp fenced_or_plain_update(changeset, existing, opts) do
    case Keyword.get(opts, :if_rev) do
      expected when is_binary(expected) and expected != "" ->
        fenced_update(changeset, existing, expected)

      _ ->
        Repo.update(changeset)
    end
  end

  defp fenced_update(%Ecto.Changeset{valid?: false} = changeset, _existing, _expected),
    do: {:error, changeset}

  defp fenced_update(%Ecto.Changeset{} = changeset, %Document{} = existing, expected) do
    # Set from the changeset's computed changes (encrypted content, the freshly
    # generated rev, projected fields, scope). `updated_at` is stamped here since
    # `update_all` bypasses the schema's autogenerated timestamp. The
    # `WHERE rev = expected` clause is the fence: a concurrent write that bumped
    # the rev — already committed OR still in-flight (Postgres row-locks the
    # UPDATE until that txn commits, then re-evaluates the WHERE) — leaves 0 rows
    # matched, so a stale write can never clobber the newer one.
    set =
      changeset.changes
      |> Map.to_list()
      |> Keyword.put_new(:updated_at, DateTime.utc_now())

    query =
      from(d in Document,
        where: d.id == ^existing.id and d.rev == ^expected,
        select: d
      )

    case Repo.update_all(query, set: set) do
      {1, [doc]} ->
        {:ok, doc}

      {0, _} ->
        # Distinguish a vanished row from a rev bump — the exact shape of
        # `fenced_delete/1` so `Content.Errors` maps it identically.
        case Repo.get(Document, existing.id) do
          nil ->
            {:error, :not_found}

          %Document{rev: actual} ->
            {:error, {:rev_mismatch, %{expected: expected, actual: actual, id: existing.doc_id}}}
        end
    end
  end

  @doc false
  def generate_id(type) do
    # [doc-id-collision-overwrite] The old `:rand.uniform(999_999)` drew from a
    # 1M-value space, so an id-less `create` or a `clone_document`/"Duplicate"
    # that happened to draw a number already used by an unrelated same-type doc
    # landed in the write path as a `prev_doc` UPDATE — SILENTLY OVERWRITING that
    # doc (the UPDATE branch never errors on collision). Draw 8 bytes (64 bits)
    # of strong entropy instead so a collision is negligible, while keeping the
    # id shape readable (`<type>-<hex>`).
    "#{type}-#{:crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)}"
  end

  @doc false
  def generate_rev do
    :crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower)
  end
end
