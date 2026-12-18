defmodule Barkpark.Search.TextConfigReindex do
  @moduledoc """
  Recomputes the language vectors of one dataset's documents after its
  full-text language changed (gh-23003, `Barkpark.Search.TextConfig`).

  ## Online

  The documents are walked in id order, `:batch` rows per statement, each
  statement its own transaction. A statement is an `UPDATE` of at most
  `:batch` rows: it takes the row locks of those rows and the `ROW EXCLUSIVE`
  table lock every write takes, never a lock that blocks a read or a write of
  another row. A write to a row of the current batch waits for that batch
  only. Search keeps answering throughout: a row not reached yet still holds
  the vector it had, and the retriever matches a row with no language vector
  through `search_vector`.

  The language is read from `datasets` inside each statement, and each row is
  computed from its own current version (the `SET` reads the updated row, not
  a copy read earlier), so a concurrent document write, whose trigger uses the
  same setting, cannot be overwritten with older text.

  ## What a batch writes

    * `search_vector_lang`: the folded vector in the dataset's language, or
      NULL in `english`. A row already NULL in an `english` dataset is not
      written.
    * `public_search_vector`, only on a row that has one (a document with a
      restricted field): recomputed so it is in the same language.

  `:pause_ms` sleeps between batches, to leave room for other writers on a
  busy box. Running it twice writes the same values again.
  """

  alias Barkpark.Repo

  @default_batch 1_000

  @type stats :: %{
          batches: non_neg_integer(),
          rows: non_neg_integer(),
          written: non_neg_integer(),
          config: String.t(),
          ms: non_neg_integer(),
          max_batch_ms: non_neg_integer()
        }

  @doc """
  Reindexes every document of `dataset_id`. Options: `:batch` (rows per
  statement, default #{@default_batch}), `:pause_ms` (default 0) and
  `:on_batch`, a function given each batch's `%{rows:, written:, ms:}`.
  """
  @spec run(Ecto.UUID.t(), keyword()) :: stats()
  def run(dataset_id, opts \\ []) do
    batch = opts |> Keyword.get(:batch, @default_batch) |> max(1)
    pause = Keyword.get(opts, :pause_ms, 0)
    on_batch = Keyword.get(opts, :on_batch, fn _ -> :ok end)
    started = System.monotonic_time(:millisecond)

    acc = %{batches: 0, rows: 0, written: 0, max_batch_ms: 0}
    acc = walk(dataset_id, nil, batch, pause, on_batch, acc)

    Map.merge(acc, %{
      config: Barkpark.Search.TextConfig.get(dataset_id),
      ms: System.monotonic_time(:millisecond) - started
    })
  end

  defp walk(dataset_id, after_id, batch, pause, on_batch, acc) do
    t0 = System.monotonic_time(:millisecond)

    %{rows: [[last_id, rows, written]]} =
      Repo.query!(
        """
        WITH cfg AS MATERIALIZED (
          SELECT public.bp_dataset_search_config($1::text::uuid) AS c
        ), batch AS MATERIALIZED (
          SELECT id FROM documents
          WHERE dataset_id = $1::text::uuid AND ($2::uuid IS NULL OR id > $2::uuid)
          ORDER BY id
          LIMIT $3
        ), upd AS (
          UPDATE documents d
          SET search_vector_lang = CASE WHEN cfg.c IS NULL THEN NULL
                ELSE public.bp_search_vector_lang(cfg.c, d.title, d.content) END,
              public_search_vector = CASE WHEN d.public_search_vector IS NULL THEN NULL
                ELSE public.bp_public_search_vector(d.type, d.dataset, d.dataset_id, d.title, d.content) END
          FROM cfg
          WHERE d.id IN (SELECT id FROM batch)
            AND d.dataset_id = $1::text::uuid
            AND NOT (cfg.c IS NULL AND d.search_vector_lang IS NULL
                     AND d.public_search_vector IS NULL)
          RETURNING 1
        )
        SELECT (SELECT max(id::text) FROM batch), (SELECT count(*) FROM batch),
               (SELECT count(*) FROM upd)
        """,
        [dataset_id, after_id && Ecto.UUID.dump!(after_id), batch],
        timeout: :infinity
      )

    case last_id do
      nil ->
        acc

      _ ->
        ms = System.monotonic_time(:millisecond) - t0
        on_batch.(%{rows: rows, written: written, ms: ms})
        if pause > 0, do: Process.sleep(pause)

        acc = %{
          acc
          | batches: acc.batches + 1,
            rows: acc.rows + rows,
            written: acc.written + written,
            max_batch_ms: max(acc.max_batch_ms, ms)
        }

        walk(dataset_id, last_id, batch, pause, on_batch, acc)
    end
  end
end
