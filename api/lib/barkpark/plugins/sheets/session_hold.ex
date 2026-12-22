defmodule Barkpark.Plugins.Sheets.SessionHold do
  @moduledoc """
  Sheets' answer to `Barkpark.Content.DocumentHold`: while a sheet is being
  deleted or replaced, no session of it takes an edit or saves.

  A hold is one entry in a registry, owned by the process that deletes. It covers
  one sheet, a dataset or a workspace. The sessions that are open are told; one
  that starts later looks here first (`current/1`), so nothing slips in between.
  The entry goes when it is released or its process dies.

  Before it is held, a session saves what is waiting. If it cannot, one sheet is
  not deleted or replaced; a dataset or a workspace is, and it is logged. When the
  hold is released after a write, the open sessions end: they have nothing unsaved.
  """
  @behaviour Barkpark.Content.DocumentHold

  alias Barkpark.Plugins.Sheets.Session

  require Logger

  @registry Barkpark.Plugins.Sheets.SessionHoldRegistry

  @impl true
  def take({:document, type, _, _, _, _}, _kind) when type not in ["sheet", nil], do: nil

  def take(target, kind) do
    if Session.running?() do
      ref = make_ref()
      {:ok, _} = Registry.register(@registry, key(target), {ref, kind, target})
      hold = {ref, kind, target}

      case Enum.find_value(open(target), &refusal(&1, hold)) do
        nil ->
          hold

        reason ->
          release(hold, :kept)
          {:refused, reason}
      end
    end
  end

  defp refusal({{dataset, _, _, slug}, pid}, {ref, kind, target}) do
    one_sheet? = elem(target, 0) == :document

    case Session.begin_hold(pid, self(), ref, kind, target) do
      {:error, reason} when one_sheet? ->
        "the open sheet has edits that could not be saved first (#{inspect(reason)})"

      :busy when one_sheet? and kind != :delete ->
        "the open sheet is busy and could not save its latest edits first. Try again"

      problem when problem not in [:ok, :gone] ->
        Logger.error(
          "[Sheets] #{dataset}/#{slug} is deleted with edits it could not save: #{inspect(problem)}"
        )

        nil

      _ ->
        nil
    end
  end

  @impl true
  def release({ref, kind, target}, outcome) do
    # First let go, then tell the sessions: one that starts in between reads the
    # stored row after the write, and is not held.
    Registry.unregister_match(@registry, key(target), {ref, :_, :_})

    ended =
      for {session_key, pid} <- open(target),
          Session.end_hold(pid, ref, outcome) == :ended,
          do: session_key

    if kind != :delete and outcome == :written,
      do: Enum.each(announced(kind, target, ended), &Session.announce_reload/1)

    :ok
  end

  # A restore or an import is announced also when nobody had an edit open: a grid
  # that only shows the sheet refetches on it.
  defp announced(kind, {:document, _, id, ds, ws, project}, []) when kind in [:restore, :import],
    do: [{ds, ws, project, id}]

  defp announced(_kind, _target, ended), do: ended

  @doc "The holds that may cover a sheet, as `{holder, ref, kind, target}`."
  @spec holds(String.t(), String.t()) :: [tuple()]
  def holds(dataset, slug) do
    workspaces =
      Registry.select(@registry, [{{{:workspace, :_}, :"$1", :"$2"}, [], [{{:"$1", :"$2"}}]}])

    for {pid, {ref, kind, target}} <-
          Registry.lookup(@registry, {dataset, slug}) ++
            Registry.lookup(@registry, {dataset, :all}) ++ workspaces,
        Process.alive?(pid),
        do: {pid, ref, kind, target}
  end

  @doc "The first of `holds` that covers this session, or nil."
  @spec covering([tuple()], map()) :: tuple() | nil
  def covering(holds, state),
    do: Enum.find(holds, fn {_, _, _, target} -> covers?(target, state) end)

  @doc "The hold that covers this session now, or nil."
  @spec current(map()) :: tuple() | nil
  def current(state), do: state.dataset |> holds(state.slug) |> covering(state)

  @doc "Whether another process holds this one sheet."
  @spec held_by_other?(Barkpark.Content.DocumentHold.target()) :: boolean()
  def held_by_other?({:document, _, slug, dataset, _, _} = target) do
    Session.running?() and
      Enum.any?(holds(dataset, slug), fn {pid, _, _, held} -> pid != self() and held == target end)
  end

  @doc "Whether `target` is this session's own sheet. The row it loaded says so."
  @spec covers?(Barkpark.Content.DocumentHold.target(), map()) :: boolean()
  def covers?({:document, _, id, ds, ws, project}, state),
    do: id == state.slug and ds == state.dataset and same_scope?(ws, project, state)

  def covers?({:dataset, ds, ws, project}, state),
    do: ds == state.dataset and same_scope?(ws, project, state)

  def covers?({:workspace, ws}, state), do: ws == state.workspace_id

  # An id neither side knows says nothing. A hold too many only refuses an edit
  # for a moment; two different ids are two different sheets.
  defp same_scope?(ws, project, state),
    do: agree?(ws, state.workspace_id) and agree?(project, state.project_id)

  defp agree?(a, b), do: is_nil(a) or is_nil(b) or a == b

  defp key({:document, _, id, ds, _, _}), do: {ds, id}
  defp key({:dataset, ds, _, _}), do: {ds, :all}
  defp key({:workspace, ws}), do: {:workspace, ws}

  defp open(target) do
    Session.live_sessions()
    |> Enum.filter(fn {{ds, ws, _project, id}, _pid} ->
      case target do
        {:document, _, t_id, t_ds, _, _} -> id == t_id and ds == t_ds
        {:dataset, t_ds, _, _} -> ds == t_ds
        {:workspace, t_ws} -> ws == t_ws
      end
    end)
    |> Enum.sort()
  end
end
