defmodule Barkpark.Content.Derived.Worker do
  @moduledoc """
  Runs the derived-field rules (publish hooks, gh-23013) as Oban jobs, so a
  failure is retried and stays on record.

  ## Two modes

    * `"doc"`: recompute one published document (`Engine.recompute/3`), then
      enqueue a `"doc"` job for every document whose rules read it through a
      reference (`Engine.referrers/4`, a page at a time).
    * `"type"`: the recompute command. Enqueues a `"doc"` job for every
      published document of a type, a page per job, each page continuing
      from the last pk.

  ## Loop safety

  A derived write never fires `:after_publish` (see `Engine`), so the only
  way a run starts another is the cascade below, and the cascade stops on its
  own:

    * a job triggered by a publish, unpublish, delete or recompute
      (`"cascade" => true`) always enqueues the documents that read it, since
      their source just changed;
    * a cascaded job enqueues further ONLY when its own derived values
      changed, so an acyclic graph reaches a fixed point;
    * a `via` chain that loops is refused by `Engine.compute/4`, and the
      cascade depth is capped at `@max_depth`. Both cancel the job with the
      reason on record, never silently.

  ## One transaction

  A `"doc"` job's write and the jobs it enqueues for the documents that read
  it commit together: a failure after the write rolls both back, and the
  retry redoes both, so no update commits without its cascade. A `"type"`
  page and its continuation commit together too.

  ## Failures

  A failed write (a refused changeset, a database error, a raise) returns
  `{:error, reason}`: Oban records it on the job and retries with backoff up
  to `@max_attempts`, after which the job is `discarded` with every attempt's
  error kept. A cycle or a depth overrun is `{:cancel, reason}`: retrying
  cannot fix it. `Barkpark.Content.Derived.Runs` lists all of them, and each
  failure is also logged.
  """

  use Oban.Worker,
    queue: :default,
    max_attempts: 5,
    unique: [
      keys: [:mode, :doc_id, :type, :cascade, :dataset, :workspace_id, :project_id, :after],
      states: [:available, :scheduled],
      period: 60
    ]

  require Logger

  alias Barkpark.Content.Broadcast
  alias Barkpark.Content.Derived.Engine
  alias Barkpark.Repo

  @max_depth 16
  @page 200
  @scope_keys ["workspace_id", "project_id", "dataset"]

  @doc "The cascade depth past which a job cancels."
  def max_depth, do: @max_depth

  @doc "Args for a job on one document."
  @spec doc_args(map(), String.t(), String.t() | nil, keyword()) :: map()
  def doc_args(scope, doc_id, type, opts \\ []) do
    scope
    |> Map.take(@scope_keys)
    |> Map.merge(%{
      "mode" => "doc",
      "doc_id" => doc_id,
      "type" => type,
      "trigger" => Keyword.get(opts, :trigger, "publish"),
      "depth" => Keyword.get(opts, :depth, 0),
      "cascade" => Keyword.get(opts, :cascade, true)
    })
    |> put_new("source_id", Keyword.get(opts, :source_id))
  end

  @doc "Args for the recompute of a whole type."
  @spec type_args(map(), String.t()) :: map()
  def type_args(scope, type) do
    scope
    |> Map.take(@scope_keys)
    |> Map.merge(%{"mode" => "type", "type" => type, "trigger" => "recompute"})
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"mode" => "doc", "doc_id" => doc_id} = args})
      when is_binary(doc_id) do
    depth = args["depth"] || 0

    if depth > @max_depth do
      fail(args, :cancel, "cascade stopped at depth #{depth} (max #{@max_depth}) on #{doc_id}")
    else
      args
      |> run_doc(doc_id, depth)
      |> case do
        {:ok, _outcome} -> :ok
        {:error, {:cycle, message}} -> fail(args, :cancel, message)
        {:error, reason} -> fail(args, :error, "#{doc_id}: #{inspect(reason)}")
      end
    end
  end

  def perform(%Oban.Job{args: %{"mode" => "type", "type" => type} = args}) when is_binary(type) do
    atomically(fn ->
      page = Engine.type_page(args, type, args["after"], page_size())

      page
      |> Enum.map(fn {_pk, doc_id} ->
        args
        |> doc_args(doc_id, type, trigger: "recompute", cascade: true)
        |> new()
      end)
      |> enqueue!()

      if length(page) == page_size() do
        {last_pk, _} = List.last(page)
        enqueue!([args |> Map.put("after", last_pk) |> new()])
      end

      :ok
    end)
    |> case do
      {:ok, :ok} -> :ok
      {:error, reason} -> fail(args, :error, "#{type}: #{inspect(reason)}")
    end
  end

  def perform(_job), do: {:cancel, "unknown derived-field job"}

  # The write and its cascade, in one transaction (see "One transaction").
  defp run_doc(args, doc_id, depth) do
    atomically(fn ->
      case Engine.recompute(args, doc_id, args["type"]) do
        {:ok, outcome} ->
          if args["cascade"] == true or outcome == :changed, do: cascade!(args, doc_id, depth)
          outcome

        {:error, reason} ->
          Repo.rollback(reason)
      end
    end)
  end

  # The deferred broadcasts of the write go out on commit, never on rollback.
  defp atomically(fun) do
    Broadcast.with_deferred_queue(fn -> Repo.transaction(fun) end)
  end

  defp cascade!(args, doc_id, depth, after_pk \\ nil) do
    page = Engine.referrers(args, doc_id, args["type"], after_pk, page_size())

    page
    |> Enum.map(fn {_pk, referrer, type} ->
      args
      |> doc_args(referrer, type,
        trigger: "cascade",
        depth: depth + 1,
        cascade: false,
        source_id: doc_id
      )
      |> new()
    end)
    |> enqueue!()

    if length(page) == page_size() do
      {last_pk, _, _} = List.last(page)
      cascade!(args, doc_id, depth, last_pk)
    end

    :ok
  end

  # One insert per job, so each gets its own uniqueness check: a document
  # already waiting for a run is not queued twice. A refused insert rolls the
  # transaction back.
  defp enqueue!(changesets) do
    Enum.each(changesets, fn changeset ->
      case Oban.insert(changeset) do
        {:ok, _job} -> :ok
        {:error, reason} -> Repo.rollback({:enqueue_failed, reason})
      end
    end)
  end

  defp fail(args, kind, message) do
    Logger.warning(
      "derived fields: #{kind} for #{args["type"]} #{args["doc_id"]} in " <>
        "#{args["dataset"]} (workspace #{args["workspace_id"] || "none"}): #{message}"
    )

    {kind, message}
  end

  defp page_size,
    do: Application.get_env(:barkpark, __MODULE__, []) |> Keyword.get(:page, @page)

  defp put_new(map, _key, nil), do: map
  defp put_new(map, key, value), do: Map.put(map, key, value)
end
