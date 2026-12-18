defmodule Barkpark.Search.TextConfig do
  @moduledoc """
  The full-text language of a dataset (gh-23003, task-a8508a0c3d5a7543).

  `datasets.search_config` names the Postgres text search config a dataset's
  documents are stemmed in: `english` (the default) or `norwegian`. The
  allowlist is `configs/0` here and a CHECK constraint in the database
  (migration 20261218100000), and the value only ever reaches SQL as a bound
  `$n::text::regconfig` parameter, never as text in a statement.

  In `english` nothing changes: `search_vector` and the English tsqueries the
  retriever has always used. Any other config folds every weighted field with
  `bp_fold` before stemming (`documents.search_vector_lang`), and the query is
  folded the same way, so "bøkene" and "bok" meet at the stem `bok`.

  Changing the setting reindexes the dataset's documents online, in batches:
  `Barkpark.Search.TextConfigReindex`.
  """

  import Ecto.Query, only: [dynamic: 2]

  alias Barkpark.Repo

  @default "english"
  @configs [@default, "norwegian"]

  @doc "The configs a dataset may use."
  @spec configs() :: [String.t()]
  def configs, do: @configs

  @spec default() :: String.t()
  def default, do: @default

  @spec valid?(term()) :: boolean()
  def valid?(config), do: config in @configs

  @doc """
  The config of the dataset `scope` resolves to (`resolve_opts` as
  `Content.resolve_read_dataset_id/2` takes them). `english` when the scope
  names no dataset row. Read once per request when `opts[:memoize]` is set.
  """
  @spec for_scope(String.t(), keyword(), keyword()) :: String.t()
  def for_scope(scope, resolve_opts, opts \\ []) do
    Barkpark.Content.WriteScope.request_memo(
      opts,
      {:search_text_config, scope, resolve_opts},
      fn ->
        case Barkpark.Content.resolve_read_dataset_id(scope, resolve_opts) do
          id when is_binary(id) -> get(id)
          _ -> @default
        end
      end
    )
  end

  @doc "The config of one dataset, `english` when there is no such row."
  @spec get(Ecto.UUID.t()) :: String.t()
  def get(dataset_id) do
    case Repo.query!("SELECT search_config FROM datasets WHERE id = $1::text::uuid", [dataset_id]) do
      %{rows: [[config]]} when config in @configs -> config
      _ -> @default
    end
  end

  @doc """
  Sets a dataset's config. Writes the setting only; the documents follow when
  `Barkpark.Search.TextConfigReindex.run/2` has run over the dataset. Until
  then a document not yet reindexed is matched by the vector it has.
  """
  @spec put(Ecto.UUID.t(), String.t()) ::
          {:ok, %{from: String.t(), to: String.t()}} | {:error, :invalid_config | :not_found}
  def put(dataset_id, config) do
    if valid?(config) do
      %{rows: rows} =
        Repo.query!(
          """
          UPDATE datasets ds SET search_config = $2, updated_at = now() AT TIME ZONE 'utc'
          FROM (SELECT id, search_config FROM datasets WHERE id = $1::text::uuid FOR UPDATE) old
          WHERE ds.id = old.id
          RETURNING old.search_config
          """,
          [dataset_id, config]
        )

      case rows do
        [[from]] -> {:ok, %{from: from, to: config}}
        [] -> {:error, :not_found}
      end
    else
      {:error, :invalid_config}
    end
  end

  # ── The query side ────────────────────────────────────────────────────────

  @doc """
  The statement that turns a batch of word and phrase sources into tsquery
  text (`DocumentsRetriever`'s `resolve_tsqueries`), and the parameters it
  takes after the five source arrays. `english` is the statement the retriever
  always ran. Another config folds each source and stems it in that config.
  """
  @spec tsquery_select(String.t()) :: {String.t(), list()}
  def tsquery_select(@default) do
    {"""
     SELECT
       CASE WHEN k = 'phrase' THEN phraseto_tsquery('english', e)::text
            ELSE (to_tsquery('english', e) || to_tsquery('simple', s))::text END,
       CASE WHEN k = 'phrase' THEN phraseto_tsquery('english', e)::text
            ELSE (to_tsquery('english', ep) || to_tsquery('simple', sp))::text END,
       CASE WHEN k = 'phrase' THEN numnode(phraseto_tsquery('english', e))
            ELSE numnode(to_tsquery('english', e)) END
     FROM unnest($1::text[], $2::text[], $3::text[], $4::text[], $5::text[])
       WITH ORDINALITY AS t(k, e, s, ep, sp, o)
     ORDER BY o
     """, []}
  end

  def tsquery_select(config) when config in @configs do
    {"""
     SELECT
       CASE WHEN k = 'phrase' THEN phraseto_tsquery($6::text::regconfig, bp_fold(e))::text
            ELSE (to_tsquery($6::text::regconfig, bp_fold(e)) || to_tsquery('simple', s))::text END,
       CASE WHEN k = 'phrase' THEN phraseto_tsquery($6::text::regconfig, bp_fold(e))::text
            ELSE (to_tsquery($6::text::regconfig, bp_fold(ep)) || to_tsquery('simple', sp))::text END,
       CASE WHEN k = 'phrase' THEN numnode(phraseto_tsquery($6::text::regconfig, bp_fold(e)))
            ELSE numnode(to_tsquery($6::text::regconfig, bp_fold(e))) END
     FROM unnest($1::text[], $2::text[], $3::text[], $4::text[], $5::text[])
       WITH ORDINALITY AS t(k, e, s, ep, sp, o)
     ORDER BY o
     """, [config]}
  end

  @doc "The ranking's fallback query: the whole positive query, as plain words."
  def plain_query(@default, text),
    do: dynamic([_d], fragment("plainto_tsquery('english', ?)", ^text))

  def plain_query(config, text) when config in @configs,
    do: dynamic([_d], fragment("plainto_tsquery(?::text::regconfig, bp_fold(?))", ^config, ^text))

  @doc "0.3 when `vector` holds the words of `text` next to each other, else 0."
  def phrase_bonus(@default, vector, text),
    do:
      dynamic(
        [_d],
        fragment(
          "(CASE WHEN ? @@ phraseto_tsquery('english', ?) THEN 0.3 ELSE 0.0 END)",
          ^vector,
          ^text
        )
      )

  def phrase_bonus(config, vector, text) when config in @configs,
    do:
      dynamic(
        [_d],
        fragment(
          "(CASE WHEN ? @@ phraseto_tsquery(?::text::regconfig, bp_fold(?)) THEN 0.3 ELSE 0.0 END)",
          ^vector,
          ^config,
          ^text
        )
      )
end
