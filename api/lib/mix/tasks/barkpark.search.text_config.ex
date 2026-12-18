defmodule Mix.Tasks.Barkpark.Search.TextConfig do
  @moduledoc """
  Show or set the full-text language of a dataset (gh-23003), and reindex its
  documents online.

      mix barkpark.search.text_config DATASET_ID                 # show
      mix barkpark.search.text_config DATASET_ID norwegian       # set + reindex
      mix barkpark.search.text_config DATASET_ID english --batch 500 --pause-ms 50
      mix barkpark.search.text_config DATASET_ID --reindex       # reindex only

  The languages are `#{Enum.join(Barkpark.Search.TextConfig.configs(), "`, `")}`;
  `english` is the default every dataset starts with. Setting a language
  writes the setting, then recomputes the dataset's documents in batches
  (`Barkpark.Search.TextConfigReindex`): no table lock, search keeps
  answering. The reindex is safe to run again, so an interrupted run is
  finished with `--reindex`.
  """
  @shortdoc "Show or set a dataset's full-text language and reindex it online"

  use Mix.Task

  alias Barkpark.Search.{TextConfig, TextConfigReindex}

  @switches [batch: :integer, pause_ms: :integer, reindex: :boolean]

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.config")
    Barkpark.OneShot.boot!()

    {opts, argv, invalid} = OptionParser.parse(args, strict: @switches)
    if invalid != [], do: Mix.raise("Unknown arguments: #{inspect(invalid)}")

    case argv do
      [dataset_id] ->
        dataset_id = uuid!(dataset_id)

        if opts[:reindex],
          do: reindex(dataset_id, opts),
          else: Mix.shell().info("#{dataset_id}\t#{TextConfig.get(dataset_id)}")

      [dataset_id, config] ->
        dataset_id = uuid!(dataset_id)

        case TextConfig.put(dataset_id, config) do
          {:ok, %{from: from, to: to}} ->
            Mix.shell().info("#{dataset_id}\t#{from} -> #{to}")
            reindex(dataset_id, opts)

          {:error, :invalid_config} ->
            Mix.raise(
              "Unknown language #{inspect(config)}; one of #{inspect(TextConfig.configs())}"
            )

          {:error, :not_found} ->
            Mix.raise("No dataset #{dataset_id}")
        end

      _ ->
        Mix.raise("Usage: mix barkpark.search.text_config DATASET_ID [LANGUAGE] [--reindex]")
    end
  end

  defp reindex(dataset_id, opts) do
    stats = TextConfigReindex.run(dataset_id, Keyword.take(opts, [:batch, :pause_ms]))

    Mix.shell().info(
      "Reindexed #{stats.rows} documents (#{stats.written} written) in #{stats.batches} " <>
        "batches, #{stats.ms} ms, slowest batch #{stats.max_batch_ms} ms; language #{stats.config}."
    )
  end

  defp uuid!(id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} -> uuid
      :error -> Mix.raise("Not a dataset id: #{inspect(id)}")
    end
  end
end
