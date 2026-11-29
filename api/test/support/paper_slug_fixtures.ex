defmodule Barkpark.PaperSlugFixtures do
  @moduledoc """
  Same-slug published papers in two projects of the Default workspace, as rows
  written before the one-owner rule (task-cac83d1d04df31c4). No publish door
  can make that pair any more (`Barkpark.Content.Papers.SlugOwner`), but prod
  may already hold such rows, so the reader tests still need them.

  `legacy_twin!/2` takes a paper a test published under a slug of its own and
  moves it onto the shared slug in place. The row keeps its `inserted_at`, so
  a twin made after the first paper is the younger row.
  """

  import Ecto.Query, only: [from: 2]

  alias Barkpark.Content.Document
  alias Barkpark.Repo

  @doc "Move the published paper `doc` onto `slug`. Returns the moved row."
  def legacy_twin!(%Document{id: id, type: "paper"}, slug) when is_binary(slug) do
    {1, _} = Repo.update_all(from(d in Document, where: d.id == ^id), set: [doc_id: slug])
    Repo.get!(Document, id)
  end
end
