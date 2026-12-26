defmodule Barkpark.Content.ReleaseProofUse do
  @moduledoc "A spent proof and its sealed approval record. Never expire or recycle these IDs."

  use Ecto.Schema

  @primary_key {:proof_id, :string, autogenerate: false}
  schema "release_proof_uses" do
    field :project_id, :string
    # Not named `dataset` in the database: an earlier version's export takes a
    # column of that name for a workspace's own table (see Catalog.live_e3/1).
    field :dataset, :string, source: :dataset_slug
    field :release_id, :string
    field :receipt, :string, redact: true
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end
