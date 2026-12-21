defmodule Barkpark.Content.MutationEvent do
  use Ecto.Schema

  @primary_key {:id, :id, autogenerate: true}
  schema "mutation_events" do
    field :dataset, :string
    field :type, :string
    field :plugin_managed, :boolean, default: false
    field :doc_id, :string
    field :mutation, :string
    field :rev, :string
    field :previous_rev, :string
    field :document, :map
    # Separate from the flattened envelope shared with sync and webhooks.
    # NULL means no known content title, including events before #37335.
    field :paper_content_title, :string
    # The row's owner on an `owner_scoped` type (nil for an unowned row). The
    # only record of it once the row is gone: `ListenController.redacted_result/4`
    # holds a tombstone to it. `owner_recorded` is true on every event written
    # since the column existed, so a nil `owner_id` there means UNOWNED; false
    # (older events) means unknown.
    field :owner_id, :binary_id
    field :owner_recorded, :boolean, default: false

    # Origin tag (P2 push). Local writes carry "api"/"studio"/"cli"/"worker";
    # PULL-applied writes carry "sync" so the push outbox EXCLUDES them
    # (echo-suppression — a pulled mutation must never be pushed back).
    field :source, :string, default: "api"

    belongs_to :workspace, Barkpark.Tenancy.Workspace, type: :binary_id
    belongs_to :project, Barkpark.Tenancy.Project, type: :binary_id

    # W2 additive seam. `:dataset_entity` — the legacy `dataset` STRING field
    # still owns `:dataset` (dual presence). FK column is `dataset_id`.
    belongs_to :dataset_entity, Barkpark.Tenancy.Dataset,
      foreign_key: :dataset_id,
      type: :binary_id

    field :inserted_at, :utc_datetime_usec

    # The writing transaction's id (`xid8`), set by the column default
    # `pg_current_xact_id()`, never by Ecto. The changed-since cursor orders by
    # it (`Content.EventLog.changes_page/4`). NULL on events written before the
    # column existed. Not loaded by default; that read selects it.
    field :xact_id, :integer, writable: :never, load_in_query: false
  end
end
