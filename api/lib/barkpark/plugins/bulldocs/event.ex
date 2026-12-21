defmodule Barkpark.Plugins.Bulldocs.Event do
  @moduledoc """
  Ecto schema for `paper_events` — an append-only paper lifecycle event
  (`plan-written`, `goal-snapshot`, `phase-advanced`, …) scoped to a goal
  and/or paper. Backs the native goal-path rail (P6.U2).

  `branch` carries `alt-<n>` / `simplified-<n>` for the rail's gitGraph;
  `parent_event_id` threads the lineage chain. `payload_html` is the sidecar
  HTML the rail/diff surfaces show.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @decision_event_types ~w(simplify-accept simplify-reject)

  @doc "The `paper_events` event types that DECIDE a pending request."
  @spec decision_event_types() :: [String.t()]
  def decision_event_types, do: @decision_event_types

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "paper_events" do
    field :goal_id, :string
    field :paper_slug, :string
    field :event_type, :string
    field :branch, :string, default: "main"
    field :parent_event_id, :binary_id
    field :payload_html, :string
    field :source_doc, :string

    # task-cefcbf5b3a9b1665 — the requester<->accepter identity tie.
    #
    # `actor_kind` / `actor_id` name the authenticated principal behind the
    # row (`BarkparkWeb.PaperViewer` viewer `:kind` + `:id`). NULL = legacy or
    # unattributed.
    #
    # `request_event_id` points a DECISION (`simplify-accept` /
    # `simplify-reject`) at the `simplify-request` it decides — the originating
    # intent id a consumer needs to know WHICH request was approved.
    #
    # `authorization` is the server's own verdict at write time:
    # `"authorized"` (`Events.record_decision/1` checked paper, scope, actor,
    # freshness and replay) or `"unverified"` (written through the raw
    # `create_event/1` path, nobody checked). NULL — every legacy row — reads
    # as non-authoritative too. See `Events.authoritative_decision?/1`.
    field :actor_kind, :string
    field :actor_id, :string
    field :request_event_id, :binary_id
    field :authorization, :string

    # W1.5-C tenancy scope. A paper_event FOLLOWS its goal — its scope = the
    # goal's (and its paper's) workspace/project. NULLABLE: NULL = unscoped /
    # back-compat (paper ingest still sends FLAT). Stamped on create from
    # the resolved workspace/project (Default fallback); queries filter by
    # workspace_id only when a scope is provided (nil = unscoped read).
    field :workspace_id, :binary_id
    field :project_id, :binary_id

    # The dataset of the paper the event was written on, stamped at write time
    # (task-36581225afea4b2a) so a dataset-bound token reads it off the row.
    # NULL = a goal-only event, an unscoped paper, or a legacy row: those still
    # follow their paper (`EventDataset`). `Events` checks a stamp belongs to
    # the row's own project before it is written.
    belongs_to :dataset, Barkpark.Tenancy.Dataset, type: :binary_id

    # P6.U6a (barkpark-jwai): NULL = pending intent; a timestamp = consumed by
    # the paper-side reader loop. Set on `Events.mark_processed/2`, never on
    # create — deliberately omitted from the changeset cast/validation.
    field :processed_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  @doc """
  Builds a changeset for a paper event. `event_type` is always required;
  at least one of `goal_id` / `paper_slug` must be present so the event is
  addressable on the rail.
  """
  def changeset(event, attrs) do
    event
    |> cast(attrs, [
      :goal_id,
      :paper_slug,
      :event_type,
      :branch,
      :parent_event_id,
      :payload_html,
      :source_doc,
      :workspace_id,
      :project_id,
      :dataset_id,
      :actor_kind,
      :actor_id,
      :request_event_id,
      :authorization
    ])
    |> validate_required([:event_type])
    |> validate_inclusion(:authorization, ["authorized", "unverified"])
    |> demote_unchecked_decision()
    |> validate_goal_or_paper()
    |> maybe_default_branch()
    # W16 FK-abort containment: `workspace_id` / `project_id` are real CASCADE
    # FKs (paper_events_<col>_fkey, migration 20260527170000). A concurrent
    # scope-delete (id resolved, row cascades away before insert) would raise
    # Ecto.ConstraintError out of Repo.insert — escaping block_ops.ex
    # maybe_append_paper_event/3, whose contract is "logged, never raised".
    # These map the abort to {:error, changeset} so create_event/1 returns it.
    |> foreign_key_constraint(:workspace_id)
    |> foreign_key_constraint(:project_id)
    |> foreign_key_constraint(:dataset_id)
  end

  # A decision row that arrives through the raw `create_event/1` path carries
  # no server verdict. It is NOT rejected — the store is append-only and a
  # bystander's opinion is still data — but it is stamped `"unverified"` so
  # every consumer can see that nobody checked the requester<->accepter tie.
  # Only `Events.record_decision/1`, which runs the checks, may put
  # `"authorized"` here, and it does so explicitly before this runs.
  defp demote_unchecked_decision(changeset) do
    event_type = get_field(changeset, :event_type)

    if event_type in @decision_event_types and is_nil(get_field(changeset, :authorization)) do
      put_change(changeset, :authorization, "unverified")
    else
      changeset
    end
  end

  defp validate_goal_or_paper(changeset) do
    goal_id = get_field(changeset, :goal_id)
    paper_slug = get_field(changeset, :paper_slug)

    if present?(goal_id) or present?(paper_slug) do
      changeset
    else
      add_error(changeset, :goal_id, "goal_id or paper_slug is required")
    end
  end

  defp maybe_default_branch(changeset) do
    case get_field(changeset, :branch) do
      nil -> put_change(changeset, :branch, "main")
      "" -> put_change(changeset, :branch, "main")
      _ -> changeset
    end
  end

  defp present?(nil), do: false
  defp present?(""), do: false
  defp present?(value) when is_binary(value), do: true
  defp present?(_), do: false
end
