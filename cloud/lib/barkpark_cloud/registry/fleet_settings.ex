defmodule BarkparkCloud.Registry.FleetSettings do
  @moduledoc """
  isu-w5.2 — fleet-WIDE operator settings, held in a single row.

  `autoupdate_halted_reason` says why the rollout stopped by itself, in words for
  the person who resumes it. It is nil when a person halted the rollout.

  `autoupdate_halted` is the platform-operator kill
  switch that stops the `AutoupdateRolloutWorker` from ADVANCING (triggering new
  self-updates) across the whole fleet. Halting never touches settle bookkeeping
  — already in-flight boxes keep resolving so fleet state stays honest — it only
  freezes new advancement until an operator resumes.

  One row, by an index. The registry reads-or-defaults it, and locks it to change it
  and to start a server (`Registry.start_autoupdate/1`), so a halt and a start never
  pass each other.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "fleet_settings" do
    field :autoupdate_halted, :boolean, default: false
    field :autoupdate_halted_reason, :string

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  @doc "Narrow changeset — only the halt flag and its reason are castable."
  def changeset(fleet_settings, attrs) do
    fleet_settings
    |> cast(attrs, [:autoupdate_halted, :autoupdate_halted_reason])
    |> validate_required([:autoupdate_halted])
  end
end
