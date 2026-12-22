defmodule Barkpark.Content.DocumentHold do
  @moduledoc """
  Tells whoever keeps a document open outside the database that it is about to
  be deleted or replaced, and when that is over.

  A sheet that somebody has open lives in a process of its own, and that process
  saves what it holds. Without a word from here it would save a deleted sheet
  back. The Sheets plugin answers (`Barkpark.Plugin.document_hold/0`); core names
  no plugin, and with none declared `run/4` only calls its function.

  ## A hold

    * `run/4` takes a hold on each target, in one fixed order, before the
      database transaction opens. A target is one document, a whole dataset or a
      whole workspace: deleting a dataset takes ONE hold, not one per document.
    * Nested calls join the outermost one. It lets go after its transaction has
      committed or rolled back, so a batch holds everything it names to the end.
    * It never expires. It ends with the function, or with the process.
    * A holder may refuse, when it could not save what somebody had written: then
      nothing is written and `run/4` answers `{:error, {:halted, reason}}`. One that
      raises or exits is logged and passed by, and the delete goes on.
  """

  alias Barkpark.Content.DraftId

  require Logger

  @holders {__MODULE__, :holders}
  @held {__MODULE__, :held}

  @typedoc "`type` is nil when the caller did not name it. Scope ids are nil when unknown."
  @type target ::
          {:document, type :: String.t() | nil, published_id :: String.t(), dataset :: String.t(),
           workspace_id :: String.t() | nil, project_id :: String.t() | nil}
          | {:dataset, slug :: String.t(), workspace_id :: String.t(), project_id :: String.t()}
          | {:workspace, String.t()}
  @type kind :: :delete | :discard | :restore | :import

  @doc "Hold `target`. `nil` when there is nothing to hold."
  @callback take(target(), kind()) :: term() | nil | {:refused, String.t()}

  @doc "Let go. `:kept` is said only when it is known that nothing was written."
  @callback release(hold :: term(), :written | :kept) :: term()

  @doc "Replace the declared holders. Called by `Barkpark.Plugins.Registry` only."
  @spec publish([module()]) :: :ok
  def publish(modules) when is_list(modules) do
    value = modules |> Enum.uniq() |> Enum.sort()
    if :persistent_term.get(@holders, []) != value, do: :persistent_term.put(@holders, value)
    :ok
  end

  @doc "The target for one document, with the scope `opts` name."
  @spec document(String.t() | nil, String.t(), String.t(), keyword()) :: target()
  def document(type, doc_id, dataset, opts) do
    {:document, type, DraftId.published_id(doc_id), dataset, id(opts[:workspace_id]),
     id(opts[:project_id])}
  end

  defp id(value) when is_binary(value), do: value
  defp id(_none_or_sentinel), do: nil

  @doc """
  Run `fun` with every target held.

  `{:error, _}` means that nothing was written, unless `opts[:on_error]` is
  `:written` (a walk of several transactions). `opts[:holders]` replaces the
  declared holders.
  """
  @spec run([target()], kind(), (-> result), keyword()) :: result when result: term()
  def run(targets, kind, fun, opts \\ []) when is_function(fun, 0) do
    holders = opts[:holders] || :persistent_term.get(@holders, [])

    cond do
      holders == [] ->
        fun.()

      Process.get(@held) ->
        with :ok <- take(targets, kind, holders), do: fun.()

      true ->
        own(targets, kind, holders, fun, opts[:on_error] || :kept)
    end
  end

  @doc """
  Run `fun` with every document held that a `/mutate` batch removes, from before
  its transaction opens until it has committed or rolled back. A delete that
  names no type is held whatever its type is.
  """
  @spec run_batch([term()], String.t(), keyword(), (-> result)) :: result when result: term()
  def run_batch(mutations, dataset, opts, fun) do
    removed =
      for mutation when is_map(mutation) <- mutations,
          {verb, %{"id" => id} = op} when is_binary(id) <- mutation,
          verb in ~w(delete discardDraft deleteExactDraft) do
        kind = if verb == "delete" and not DraftId.draft?(id), do: :delete, else: :discard
        {kind, document(op["type"], id, dataset, opts)}
      end

    run(Keyword.get_values(removed, :delete), :delete, fn ->
      run(Keyword.get_values(removed, :discard), :discard, fun)
    end)
  end

  defp own(targets, kind, holders, fun, on_error) do
    Process.put(@held, [])

    try do
      case take(targets, kind, holders) do
        :ok -> {:ran, fun.()}
        refused -> refused
      end
    catch
      class, reason ->
        release_all(:written)
        :erlang.raise(class, reason, __STACKTRACE__)
    else
      {:ran, result} ->
        release_all(if(match?({:error, _}, result), do: on_error, else: :written))
        result

      refused ->
        release_all(:kept)
        refused
    end
  end

  defp take(targets, kind, holders) do
    wanted =
      for t <- targets |> Enum.uniq() |> Enum.sort(), not covered?(t), h <- holders, do: {t, h}

    Enum.reduce_while(wanted, :ok, fn {target, holder}, :ok ->
      case safely(holder, :take, [target, kind]) do
        {:refused, reason} ->
          {:halt, {:error, {:halted, reason}}}

        hold ->
          Process.put(@held, [{target, holder, hold} | Process.get(@held)])
          {:cont, :ok}
      end
    end)
  end

  defp covered?(target),
    do: Enum.any?(Process.get(@held), fn {held, _, _} -> covers?(held, target) end)

  defp covers?(same, same), do: true
  defp covers?({:workspace, ws}, {:document, _, _, _, ws, _}), do: true
  defp covers?({:workspace, ws}, {:dataset, _, ws, _}), do: true
  defp covers?({:dataset, ds, ws, _}, {:document, _, _, ds, ws, nil}), do: true
  defp covers?({:dataset, ds, ws, p}, {:document, _, _, ds, ws, p}), do: true
  defp covers?(_held, _target), do: false

  defp release_all(outcome) do
    held = Process.delete(@held) || []

    for {_target, holder, hold} <- held,
        hold != nil,
        do: safely(holder, :release, [hold, outcome])

    :ok
  end

  defp safely(holder, fun, args) do
    apply(holder, fun, args)
  catch
    class, reason ->
      Logger.error(
        "[DocumentHold] #{inspect(holder)}.#{fun} failed, the write goes on: " <>
          Exception.format_banner(class, reason, __STACKTRACE__)
      )

      nil
  end
end
