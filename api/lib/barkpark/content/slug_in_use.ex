defmodule Barkpark.Content.SlugInUse do
  @moduledoc """
  Sanity's slug rule, as the TanStack Studio asks it (`lib/slug-unique.ts`):
  a slug another document of the same type already has, draft or published,
  is in use.

  A slug is stored in either of two shapes: Barkpark's plain string, or
  Sanity's `{_type: "slug", current}` (imported content). Both are the same
  slug, so both are asked for (`lib/slug-shape.ts` `slugQueries`).

  One query per ask: two JSONB containment probes on `documents.content`,
  which the `documents_content_path_idx` GIN index serves, with the type and
  the caller's read scope (`Query.scope_as_id_read/3`: dataset, workspace and
  project, owner rows, grants, visible types). It answers yes or no and
  nothing about the other document, so a caller learns no more than that the
  slug is taken, and only from rows it may read.

  The write door asks it too (`findings/6`, from
  `Writer.check_document_schema/5`), so an API write or an import that
  stores a slug another document holds is flagged, or refused on a dataset
  that enforces its schema. See that function for which writes refuse.
  """

  import Ecto.Query

  alias Barkpark.Content.Document
  alias Barkpark.Content.DraftId
  alias Barkpark.Content.Query
  alias Barkpark.Repo

  @doc "The text of a slug value in either shape, or nil for none."
  @spec text(term()) :: String.t() | nil
  def text(value) when is_binary(value) and value != "", do: value
  def text(%{"current" => value}) when is_binary(value) and value != "", do: value
  def text(_value), do: nil

  @doc """
  Whether a document of `type` other than `id` (its draft or published
  version) holds `value` in its `field`, in `dataset` under `opts`'s read
  scope. `field` is a top-level name, or the names down to a slug inside
  objects (`["seo", "slug"]`), which is asked at that path, as Sanity does.
  """
  @spec taken?(
          String.t(),
          String.t() | [String.t(), ...],
          String.t(),
          String.t(),
          String.t(),
          keyword()
        ) :: boolean()
  def taken?(type, field, value, id, dataset, opts) when is_binary(field),
    do: taken?(type, [field], value, id, dataset, opts)

  def taken?(type, [_ | _] = path, value, id, dataset, opts)
      when is_binary(type) and is_binary(value) and value != "" and
             is_binary(id) and is_binary(dataset) do
    pub = DraftId.published_id(id)
    plain = nest(path, value)
    sanity = nest(path, %{"current" => value})

    from(d in Document,
      where: d.type == ^type and d.doc_id not in ^[pub, DraftId.draft_id(pub)],
      where: fragment("? @> ?", d.content, ^plain) or fragment("? @> ?", d.content, ^sanity)
    )
    |> Query.scope_as_id_read(dataset, opts)
    |> Repo.exists?()
  end

  def taken?(_type, _field, _value, _id, _dataset, _opts), do: false

  @doc """
  The slugs `content` holds under the schema's `fields`, each as
  `{chain, text}`: `chain` is the fields from the top-level one down to the
  slug field (one long for a top-level slug, longer for `seo.slug`), `text`
  the slug's text in either shape. A slug inside an object is walked; one in
  an array's row is not, as Sanity asks it. Empty slugs are left out.
  """
  @spec slugs(term(), term()) :: [{[map(), ...], String.t()}]
  def slugs(fields, content) when is_list(fields) and is_map(content) do
    for field <- fields, named?(field), slug <- walk(field, content, []), do: slug
  end

  def slugs(_fields, _content), do: []

  @doc """
  The write door's ask: one finding (code `:slug_in_use`, path `/slug` or
  `/seo/slug`) per slug in `content` that another document of `type` holds,
  draft or published, in either shape, in `dataset` under `opts`'s read
  scope. `id` is the written document's id, whose own versions never count.
  """
  @spec findings(String.t(), term(), term(), String.t(), String.t(), keyword()) :: [map()]
  def findings(type, fields, content, id, dataset, opts) when is_binary(id) do
    for {chain, value} <- slugs(fields, content),
        names = Enum.map(chain, & &1["name"]),
        taken?(type, names, value, id, dataset, opts) do
      %{
        path: "/" <> Enum.join(names, "/"),
        message: "Slug is already in use",
        code: :slug_in_use,
        params: %{slug: value}
      }
    end
  end

  def findings(_type, _fields, _content, _id, _dataset, _opts), do: []

  defp walk(%{"type" => "slug", "name" => name} = field, content, chain) do
    case text(Map.get(content, name)) do
      nil -> []
      value -> [{Enum.reverse([field | chain]), value}]
    end
  end

  defp walk(%{"name" => name, "fields" => subfields} = field, content, chain)
       when is_list(subfields) do
    case Map.get(content, name) do
      %{} = inner ->
        for sub <- subfields, named?(sub), slug <- walk(sub, inner, [field | chain]), do: slug

      _ ->
        []
    end
  end

  defp walk(_field, _content, _chain), do: []

  defp named?(field), do: is_map(field) and is_binary(field["name"]) and field["name"] != ""

  # The containment probe for `value` at `path`: %{"seo" => %{"slug" => value}}.
  defp nest(path, value), do: List.foldr(path, value, &%{&1 => &2})
end
