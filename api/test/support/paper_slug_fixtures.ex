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

  @doc """
  `Content.upsert_paper/1` that, when the slug is owned by another project
  (`{:slug_taken, _}`), births the paper under a slug of its own and moves it
  onto the shared slug: the legacy pair. Every later write from that project
  updates its own row through the real door. Note that the birth broadcasts on
  the other slug's topic, so a test that needs the shared topic to see the
  birth must not lean on this.
  """
  def upsert_paper(attrs) when is_map(attrs) do
    case Barkpark.Content.upsert_paper(attrs) do
      {:error, {:slug_taken, %{slug: slug}}} ->
        {:ok, born} =
          Barkpark.Content.upsert_paper(Map.put(attrs, "slug", slug <> "-legacy-twin"))

        {:ok, legacy_twin!(born, slug)}

      other ->
        other
    end
  end

  @doc "Move the published paper `doc` onto `slug`. Returns the moved row."
  def legacy_twin!(%Document{id: id, type: "paper"}, slug) when is_binary(slug) do
    {1, _} = Repo.update_all(from(d in Document, where: d.id == ^id), set: [doc_id: slug])
    Repo.get!(Document, id)
  end
end
