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
    # The row's owner on an `owner_scoped` type (nil otherwise, and on events
    # written before the column). The only record of it once the row is gone:
    # `ListenController.redacted_result/4` holds a tombstone to it.
    field :owner_id, :binary_id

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
  end
end
