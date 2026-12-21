defmodule Barkpark.Repo.Migrations.PinScheduledPublishApproval do
  use Ecto.Migration

  def change do
    alter table(:scheduled_publishes) do
      # Legacy schedules have no evidence of consent and fail closed at run time.
      add :approval_digest, :text
    end
  end
end
