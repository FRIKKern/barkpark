defmodule Barkpark.Content.Papers.VisibilityEpoch do
  @moduledoc """
  A revision alone can vouch for the current reader projection only while
  its schema generations still match. The database captures them at the
  start of the integer paper revision. A missing stamp fails closed.

  Generations cover a whole workspace and dataset plus its shared schemas.
  Changing any paper field or named object definition invalidates revision
  proof even for unchanged fields. A current fingerprint still works.
  """

  import Ecto.Query
  alias Barkpark.Content.Document
  alias Barkpark.Repo

  def check(%Document{} = paper, {:revision, _}) do
    current =
      from d in Document,
        where: d.id == ^paper.id and d.rev == ^paper.rev,
        where:
          fragment(
            "paper_visibility_epoch = paper_visibility_epoch(?, ?)",
            d.dataset,
            d.workspace_id
          )

    if Repo.exists?(current), do: :ok, else: Barkpark.PortableDoc.Bpml.WriteWall.view_changed()
  end

  def check(_paper, _proof), do: :ok
end
