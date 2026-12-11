defmodule Barkpark.Media.Storage.ShareSweep do
  @moduledoc """
  Finds media folder share links left inconsistent by older code (#36425, item 3).

  Two cases:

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

  Reports never contain a token.
  """

  alias Barkpark.Content
  alias Barkpark.Content.{DraftId, Document}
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
  @spec plan(keyword()) :: %{drifted: [drifted()], duplicated: [duplicated()]}
  def plan(opts \\ []) do
    %{drifted: drifted(opts[:dataset]), duplicated: duplicated(opts[:dataset])}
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
  Prints the report and, with `apply: true`, resets the drifted drafts.

  The one door behind `mix barkpark.media.share_sweep` and
  `Barkpark.Release.media_share_sweep/1`. `puts` takes each output line.
  Returns the plan and the reset stats (`nil` on a report-only run).
  """
  @spec run(keyword(), (String.t() -> any())) :: %{
          plan: %{drifted: [drifted()], duplicated: [duplicated()]},
          stats: %{reset: non_neg_integer(), skipped: non_neg_integer(), errors: [term()]} | nil
        }
  def run(opts \\ [], puts \\ &IO.puts/1) do
    scope = Keyword.take(opts, [:dataset])
    plan = plan(scope)
    live = Enum.count(plan.drifted, & &1.live)

    puts.("""
    drifted      #{length(plan.drifted)}   (draft link differs from the published link; #{live} with a live old token)
    duplicated   #{length(plan.duplicated)}   (one token on more than one folder; resolve refuses it)
    """)

    Enum.each(plan.drifted, fn row ->
      puts.(
        "  drifted    #{row.dataset} #{row.workspace_id || "-"} #{row.project_id || "-"} " <>
          "#{row.doc_id} #{row.kind}#{if row.live, do: " live", else: ""}"
      )
    end)

    Enum.each(plan.duplicated, fn %{dataset: ds, folders: folders} ->
      names = Enum.map_join(folders, ", ", &"#{&1.workspace_id || "-"}/#{&1.doc_id}")
      puts.("  duplicated #{ds} #{names}")
    end)

    if Keyword.get(opts, :apply, false) do
      {:ok, stats} = reset_drifted(scope)

      puts.("""
      reset        #{stats.reset}
      skipped      #{stats.skipped}   (changed since the report)
      errors       #{length(stats.errors)}
      """)

      %{plan: plan, stats: stats}
    else
      puts.("Report only: nothing was written. Re-run with --apply to reset.")
      %{plan: plan, stats: nil}
    end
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
