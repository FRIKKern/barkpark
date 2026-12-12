defmodule Barkpark.Media.Storage.ShareSweep do
  @moduledoc """
  Finds media folder share links left inconsistent by older code (#36425, item 3).

  Three cases:

    * **drifted** — a draft holds a share link that differs from the link on
      its published folder. Before #36423 a stale draft save could write an
      older link back, so a revoked or rotated token stayed enabled on the
      draft. `Share.resolve/3` serves a token found only on the draft, so a
      rotated token can still answer. `reset_drifted/1` copies the published
      link onto the draft.
    * **duplicated** — one token on more than one folder (a folder is
      `{workspace, project, published id}`), from a dataset copy made before
      #36444. `Share.resolve/3` already refuses these tokens. They are
      reported only: the folder's owner rotates the link.
    * **unpublished** — a folder with no published row whose draft still holds
      an enabled, unexpired link that was already on it when the folder was
      unpublished. Before #36607 unpublish kept the link on, so the public
      URL went on serving the draft. `turn_off_unpublished/1` turns it off.
      A link shared on the draft after the unpublish (a new token, the
      sharer's choice), or on a folder never published, is left alone.

  Reports never contain a token.
  """

  alias Barkpark.Content
  alias Barkpark.Content.{DraftId, Document, Writer}
  alias Barkpark.Content.Writer.CollectionShare
  alias Barkpark.Media.Storage.Share
  alias Barkpark.Repo

  @type_name "mediaCollection"

  @type drifted :: %{
          dataset: String.t(),
          workspace_id: String.t() | nil,
          project_id: String.t() | nil,
          doc_id: String.t(),
          kind: :token | :state,
          live: boolean()
        }

  @type unpublished :: %{
          dataset: String.t(),
          workspace_id: String.t() | nil,
          project_id: String.t() | nil,
          doc_id: String.t()
        }

  @type plan :: %{drifted: [drifted()], duplicated: [duplicated()], unpublished: [unpublished()]}

  @type stats :: %{
          reset: non_neg_integer(),
          turned_off: non_neg_integer(),
          skipped: non_neg_integer(),
          errors: [term()]
        }

  @type duplicated :: %{
          dataset: String.t(),
          folders: [
            %{workspace_id: String.t() | nil, project_id: String.t() | nil, doc_id: String.t()}
          ]
        }

  @doc """
  Read-only report. `opts[:dataset]` limits it to one dataset.

  `kind` is `:token` when the draft holds another token and `:state` when only
  `enabled` or `expiresAt` differ. `live` is true when the draft's own token
  differs, is enabled and has not expired: that token resolves today.
  """
  @spec plan(keyword()) :: plan()
  def plan(opts \\ []) do
    %{
      drifted: drifted(opts[:dataset]),
      duplicated: duplicated(opts[:dataset]),
      unpublished: unpublished(opts[:dataset])
    }
  end

  @doc """
  Copies the published link onto every drifted draft.

  Each draft is rewritten under its folder's identity lock, the lock share
  changes, publish and draft saves take, and checked again once locked, so a
  draft that changed since `plan/1` is skipped or fixed with the current link.
  """
  @spec reset_drifted(keyword()) ::
          {:ok, %{reset: non_neg_integer(), skipped: non_neg_integer(), errors: [term()]}}
  def reset_drifted(opts \\ []) do
    stats =
      opts
      |> plan()
      |> Map.fetch!(:drifted)
      |> Enum.reduce(%{reset: 0, skipped: 0, errors: []}, fn row, acc ->
        case reset_one(row) do
          {:ok, %Document{}} -> %{acc | reset: acc.reset + 1}
          {:error, reason} -> %{acc | errors: acc.errors ++ [{folder(row), safe(reason)}]}
          _skipped -> %{acc | skipped: acc.skipped + 1}
        end
      end)

    {:ok, stats}
  end

  @doc """
  Turns off the share link on every unpublished folder in the report.

  Each folder is checked again under its identity lock, with the draft row
  locked: still no published row, the link still enabled and unexpired, and
  still the token the folder held when it was unpublished. Anything else is
  skipped. Only `enabled` changes; nothing is ever turned on.
  """
  @spec turn_off_unpublished(keyword()) ::
          {:ok, %{turned_off: non_neg_integer(), skipped: non_neg_integer(), errors: [term()]}}
  def turn_off_unpublished(opts \\ []) do
    stats =
      opts
      |> Keyword.get(:dataset)
      |> unpublished()
      |> Enum.reduce(%{turned_off: 0, skipped: 0, errors: []}, fn row, acc ->
        case turn_off_one(row) do
          {:ok, %Document{}} -> %{acc | turned_off: acc.turned_off + 1}
          {:error, reason} -> %{acc | errors: acc.errors ++ [{folder(row), safe(reason)}]}
          _skipped -> %{acc | skipped: acc.skipped + 1}
        end
      end)

    {:ok, stats}
  end

  @doc """
  Prints the report and, with `apply: true`, resets the drifted drafts and
  turns off the unpublished folders' links.

  The one door behind `mix barkpark.media.share_sweep` and
  `Barkpark.Release.media_share_sweep/1`. `puts` takes each output line.
  Returns the plan and the reset stats (`nil` on a report-only run).
  """
  @spec run(keyword(), (String.t() -> any())) :: %{plan: plan(), stats: stats() | nil}
  def run(opts \\ [], puts \\ &IO.puts/1) do
    scope = Keyword.take(opts, [:dataset])
    plan = plan(scope)
    live = Enum.count(plan.drifted, & &1.live)

    puts.("""
    drifted      #{length(plan.drifted)}   (draft link differs from the published link; #{live} with a live old token)
    duplicated   #{length(plan.duplicated)}   (one token on more than one folder; resolve refuses it)
    unpublished  #{length(plan.unpublished)}   (unpublished folder whose link still serves the draft)
    """)

    Enum.each(plan.drifted, fn row ->
      puts.("  drifted     #{name(row)} #{row.kind}#{if row.live, do: " live", else: ""}")
    end)

    Enum.each(plan.duplicated, fn %{dataset: ds, folders: folders} ->
      puts.("  duplicated  " <> Enum.map_join(folders, ", ", &name(Map.put(&1, :dataset, ds))))
    end)

    Enum.each(plan.unpublished, &puts.("  unpublished #{name(&1)}"))

    if Keyword.get(opts, :apply, false) do
      {:ok, reset} = reset_drifted(scope)
      {:ok, off} = turn_off_unpublished(scope)

      stats = %{
        reset: reset.reset,
        turned_off: off.turned_off,
        skipped: reset.skipped + off.skipped,
        errors: reset.errors ++ off.errors
      }

      puts.("""
      reset        #{stats.reset}
      turned off   #{stats.turned_off}
      skipped      #{stats.skipped}   (changed since the report)
      errors       #{length(stats.errors)}
      """)

      %{plan: plan, stats: stats}
    else
      puts.("Report only: nothing was written. Re-run with --apply to reset and turn off.")
      %{plan: plan, stats: nil}
    end
  end

  # dataset/workspace/project/doc_id, "-" for a legacy row with no scope.
  defp name(row) do
    Enum.map_join([row.dataset, row.workspace_id, row.project_id, row.doc_id], "/", &(&1 || "-"))
  end

  # A changeset would carry the folder content, share token included.
  defp safe(%Ecto.Changeset{errors: errors}), do: {:invalid, Keyword.keys(errors)}
  defp safe(reason), do: reason

  defp folder(row), do: Map.take(row, [:dataset, :workspace_id, :project_id, :doc_id])

  # The identity lock comes first and serialises this with share changes,
  # publish, unpublish and draft saves. No row is locked before it.
  # `with_draft_lock/4` commits only `{:ok, %Document{}}`; a skip rolls back
  # a transaction that wrote nothing.
  defp reset_one(%{doc_id: id, dataset: dataset, workspace_id: ws, project_id: project}) do
    opts = [
      workspace_id: ws || :shared_only,
      project_id: project,
      exact_project: true,
      source: :cli,
      share_link_write: true
    ]

    CollectionShare.with_draft_lock(id, dataset, ws, fn ->
      with {:ok, %Document{} = published} <- Content.get_document(id, @type_name, dataset, opts),
           {:ok, %Document{} = draft} <-
             Content.get_document(DraftId.draft_id(id), @type_name, dataset, opts),
           %{} = link <- (published.content || %{})["shareLink"],
           %{} = held when held != link <- (draft.content || %{})["shareLink"] do
        Share.sync_draft_share_link(published, link, dataset, opts)
      else
        _ -> :skipped
      end
    end)
  end

  # Same lock order as `reset_one/1`: the identity lock, then the draft row.
  defp turn_off_one(%{doc_id: id, dataset: dataset, workspace_id: ws, project_id: project}) do
    opts = [
      workspace_id: ws || :shared_only,
      project_id: project,
      exact_project: true,
      source: :cli
    ]

    CollectionShare.with_draft_lock(id, dataset, ws, fn ->
      with {:error, :not_found} <- Content.get_document(id, @type_name, dataset, opts),
           {:ok, %Document{} = draft} <-
             Content.get_document(
               DraftId.draft_id(id),
               @type_name,
               dataset,
               [for_update: true] ++ opts
             ),
           %{"token" => token} = link when is_binary(token) <-
             (draft.content || %{})["shareLink"],
           true <- Share.link_active?(link),
           true <- held_at_unpublish?(draft, id, token) do
        turn_off_draft(draft)
      else
        _ -> :skipped
      end
    end)
  end

  # TODO(#36607): call `CollectionShare.turn_off_at_unpublish/1` once it is on
  # main. This is the same write with the same guard: `enabled` off, a new rev,
  # nothing else, and only on a `drafts.<id>` row.
  #
  # It writes with `Document.changeset/2`, outside `LiveWriteGate`, so a
  # published row is refused before any write (`live_write_gate_census_test.exs`
  # classifies this module `:drafts_only`).
  @doc false
  def turn_off_draft(%Document{doc_id: id, content: %{"shareLink" => link}} = draft)
      when is_map(link) do
    if DraftId.draft?(id) do
      content = Map.put(draft.content, "shareLink", Map.put(link, "enabled", false))

      draft
      |> Document.changeset(%{"content" => content, "rev" => Writer.generate_rev()})
      |> Repo.update()
    else
      {:error, :not_a_draft}
    end
  end

  # An unpublish revision of this folder carries the token: the link was on the
  # folder when it was unpublished, not shared on the draft afterwards.
  @held_sql """
  SELECT 1 FROM revisions r
  WHERE r.action = 'unpublish'
    AND r.type = $1
    AND r.dataset = $2
    AND r.doc_id = $3
    AND r.workspace_id IS NOT DISTINCT FROM $4::text::uuid
    AND r.project_id IS NOT DISTINCT FROM $5::text::uuid
    AND r.content->'shareLink'->>'token' = $6
  LIMIT 1
  """

  defp held_at_unpublish?(%Document{} = draft, id, token) do
    params = [@type_name, draft.dataset, id, draft.workspace_id, draft.project_id, token]
    Repo.query!(@held_sql, params).num_rows == 1
  end

  @unpublished_sql """
  SELECT d.dataset, d.workspace_id::text, d.project_id::text, substr(d.doc_id, $2 + 1),
         d.content->'shareLink'
  FROM documents d
  WHERE d.type = $1
    AND left(d.doc_id, $2) = $3
    AND ($4::text IS NULL OR d.dataset = $4)
    AND jsonb_typeof(d.content->'shareLink') = 'object'
    AND d.content->'shareLink'->>'enabled' = 'true'
    AND NOT EXISTS (
      SELECT 1 FROM documents p
      WHERE p.type = d.type
        AND p.dataset = d.dataset
        AND p.workspace_id IS NOT DISTINCT FROM d.workspace_id
        AND p.project_id IS NOT DISTINCT FROM d.project_id
        AND p.doc_id = substr(d.doc_id, $2 + 1))
    AND EXISTS (
      SELECT 1 FROM revisions r
      WHERE r.action = 'unpublish'
        AND r.type = d.type
        AND r.dataset = d.dataset
        AND r.doc_id = substr(d.doc_id, $2 + 1)
        AND r.workspace_id IS NOT DISTINCT FROM d.workspace_id
        AND r.project_id IS NOT DISTINCT FROM d.project_id
        AND r.content->'shareLink'->>'token' = d.content->'shareLink'->>'token')
  ORDER BY d.dataset, d.workspace_id, d.project_id, d.doc_id
  """

  # `link_active?/1` also checks the expiry, which SQL would have to parse.
  defp unpublished(dataset) do
    prefix = DraftId.draft_id("")

    Repo.query!(@unpublished_sql, [@type_name, String.length(prefix), prefix, dataset]).rows
    |> Enum.filter(fn [_ds, _ws, _project, _id, link] -> Share.link_active?(link) end)
    |> Enum.map(fn [ds, ws, project, id, _link] ->
      %{dataset: ds, workspace_id: ws, project_id: project, doc_id: id}
    end)
  end

  @drifted_sql """
  SELECT d.dataset, d.workspace_id::text, d.project_id::text, p.doc_id,
         d.content->'shareLink',
         d.content->'shareLink'->>'token' IS DISTINCT FROM p.content->'shareLink'->>'token'
  FROM documents d
  JOIN documents p
    ON p.type = d.type
   AND p.dataset = d.dataset
   AND p.workspace_id IS NOT DISTINCT FROM d.workspace_id
   AND p.project_id IS NOT DISTINCT FROM d.project_id
   AND p.doc_id = substr(d.doc_id, $2 + 1)
  WHERE d.type = $1
    AND left(d.doc_id, $2) = $3
    AND ($4::text IS NULL OR d.dataset = $4)
    AND jsonb_typeof(d.content->'shareLink') = 'object'
    AND jsonb_typeof(p.content->'shareLink') = 'object'
    AND d.content->'shareLink' <> p.content->'shareLink'
  ORDER BY d.dataset, d.workspace_id, d.project_id, p.doc_id
  """

  defp drifted(dataset) do
    prefix = DraftId.draft_id("")

    Repo.query!(@drifted_sql, [@type_name, String.length(prefix), prefix, dataset]).rows
    |> Enum.map(fn [ds, ws, project, id, draft_link, token?] ->
      %{
        dataset: ds,
        workspace_id: ws,
        project_id: project,
        doc_id: id,
        kind: if(token?, do: :token, else: :state),
        live: token? and Share.link_active?(draft_link)
      }
    end)
  end

  @duplicated_sql """
  SELECT dataset,
         array_agg(ARRAY[workspace_id::text, project_id::text, folder_id]
                   ORDER BY workspace_id, project_id, folder_id)
  FROM (
    SELECT DISTINCT dataset, workspace_id, project_id,
           content->'shareLink'->>'token' AS token,
           CASE WHEN left(doc_id, $2) = $3 THEN substr(doc_id, $2 + 1) ELSE doc_id END
             AS folder_id
    FROM documents
    WHERE type = $1
      AND ($4::text IS NULL OR dataset = $4)
      AND content->'shareLink'->>'token' IS NOT NULL
  ) folders
  GROUP BY dataset, token
  HAVING count(*) > 1
  ORDER BY dataset
  """

  defp duplicated(dataset) do
    prefix = DraftId.draft_id("")

    Repo.query!(@duplicated_sql, [@type_name, String.length(prefix), prefix, dataset]).rows
    |> Enum.map(fn [ds, folders] ->
      %{
        dataset: ds,
        folders:
          Enum.map(folders, fn [ws, project, id] ->
            %{workspace_id: ws, project_id: project, doc_id: id}
          end)
      }
    end)
  end
end
