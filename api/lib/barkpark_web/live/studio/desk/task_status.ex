defmodule BarkparkWeb.Studio.Desk.TaskStatus do
  @moduledoc """
  The desk Tasks sidebar's "Change status" (`Desk.TasksPanel`), as the TanStack
  Studio's `StatusToggle`: a task that is not done becomes Done, a done task
  opens again. It goes through the task verbs, as `bp task` does, never through
  a write of `lifecycle_status` (task-e9d318ece27b4906):

    * Done: the desk claims the task as `desk:<principal>` and closes it
      `done` on that claim's epoch. The desk reuses a claim it already holds.
    * Open: `Tasks.stage/3` to `"open"`, the reopen edge.

  Every honesty gate of those verbs still applies. A refusal comes back in the
  API's words (`TasksController.Params.reason_to_string/1` and its hint, or
  `TasksController.not_ready_arm/2` for a claim), and leaves the row as it was:
  another worker's live claim is never released or taken, and a claim the desk
  took for a close that was refused is released again.

  The row is read through `TasksRead.row/2`, so only a task in the desk's own
  workspace, project and dataset can be changed.

  ## Who may

  The panel is a LiveComponent, and a component's event never passes the
  LiveView's hooks (`LiveScope`'s grant gates, leave-scope, `Caps`,
  `QuotaGate`). `toggle/3` runs the same checks at the press with
  `Desk.TaskWriteGate.check/2` and derives the worker from the principal
  that passed them.
  """

  alias Barkpark.Content.CallerContext
  alias Barkpark.Content.Document
  alias Barkpark.Content.Errors
  alias Barkpark.Tasks
  alias Barkpark.Tasks.Internal
  alias BarkparkWeb.ScopeHelpers
  alias BarkparkWeb.Studio.Caps
  alias BarkparkWeb.Studio.Desk.TaskWriteGate
  alias BarkparkWeb.Studio.Desk.TasksRead
  alias BarkparkWeb.TasksController
  alias BarkparkWeb.TasksController.Params

  @typedoc "The desk's worker id and the verified principal behind it."
  @type actor ::
          %{worker: String.t(), user_id: String.t()} | %{worker: String.t(), token_id: String.t()}

  defp actor(%{current_user: %{id: id}}) when not is_nil(id),
    do: %{worker: "desk:#{id}", user_id: id}

  defp actor(%{api_token: %{id: id}}) when not is_nil(id),
    do: %{worker: "desk:token-#{id}", token_id: id}

  defp actor(_assigns), do: nil

  @doc """
  Turns the task `id` Done, or open again when it is Done, if
  `TaskWriteGate.check/2` passes `authz` now. `opts` are the desk's
  `:dataset`, `:workspace_id` and `:project_id`. Returns `:ok`, or
  `{:error, words}` with the refusal as the API (or the gate) words it.
  """
  @spec toggle(String.t(), map() | nil, keyword()) :: :ok | {:error, String.t()}
  def toggle(id, authz, opts) do
    if is_nil(actor(authz)) do
      {:error, Errors.to_envelope({:error, :unauthorized}).message}
    else
      with {:ok, resolved_authz} <- TaskWriteGate.check(authz, {:change, id}),
           do: act(id, actor(resolved_authz), resolved_authz, opts)
    end
  end

  defp act(id, actor, authz, opts) do
    scope = ScopeHelpers.scope_opts_from_assigns(authz)
    admin? = Caps.admin_seat?(authz)

    caller =
      if admin?,
        do: scope[:caller_context],
        else: CallerContext.without_admin(scope[:caller_context])

    opts = Keyword.put(opts, :caller_context, caller)

    case TasksRead.row(id, opts) do
      nil ->
        {:error, Params.reason_to_string(:not_found)}

      %Document{} = doc ->
        change = fn -> if done?(doc), do: reopen(doc, actor), else: finish(doc, actor, opts) end

        result =
          with :ok <- Barkpark.Content.LiveWriteGate.check(doc.doc_id, scope) do
            # Keep the caller through the close cascade. A refused dependent
            # must unwind the field-lock transaction before we report the error.
            Internal.with_live_write_caller(caller, fn ->
              if admin?,
                do: change.(),
                else: Internal.with_desk_field_locks(change)
            end)
          end

        case result do
          {:error, message} when is_binary(message) ->
            {:error, message}

          {:error, reason} ->
            {:error, Errors.to_envelope({:error, reason}).message}

          :ok ->
            :ok
        end
    end
  end

  defp done?(%Document{content: content}), do: (content || %{})["lifecycle_status"] == "done"

  defp reopen(doc, actor) do
    case Tasks.stage(doc.id, "open", stage_caller(actor)) do
      {:ok, _doc} -> :ok
      {:error, {:read_only_fields, _}} = error -> error
      {:error, reason} -> {:error, words(reason, :stage)}
    end
  end

  defp finish(doc, actor, opts) do
    with {:ok, epoch, took?} <- hold(doc, actor, opts) do
      close_opts =
        [observed_epoch: epoch, lifecycle_status: "done", reason: "Marked done in the desk"] ++
          caller(actor)

      case Tasks.close(doc.id, actor.worker, close_opts) do
        {:ok, _doc} ->
          :ok

        {:error, {:read_only_fields, _}} = error ->
          error

        {:error, reason} ->
          if took?,
            do: Tasks.release(doc.id, actor.worker, [observed_epoch: epoch] ++ caller(actor))

          {:error, words(reason, :close)}
      end
    end
  end

  # The claim the close runs on: the desk's own live one, or a new one.
  defp hold(doc, actor, opts) do
    case own_epoch(doc, actor.worker) do
      epoch when is_integer(epoch) ->
        {:ok, epoch, false}

      nil ->
        claim_opts =
          [
            workspace_id: Keyword.fetch!(opts, :workspace_id),
            project_id: Keyword.fetch!(opts, :project_id),
            dataset: Keyword.fetch!(opts, :dataset),
            expected_task_id: doc.id
          ] ++ caller(actor)

        case Tasks.claim_by_id(doc.doc_id, actor.worker, claim_opts) do
          {:ok, %Document{content: %{"claim" => %{"epoch" => epoch}}}} -> {:ok, epoch, true}
          {:error, :not_ready} -> {:error, not_ready(doc, actor.worker)}
          {:error, {:read_only_fields, _}} = error -> error
          {:error, reason} -> {:error, words(reason, :claim)}
        end
    end
  end

  defp own_epoch(%Document{content: content}, worker) do
    c = content || %{}

    case c["claim"] do
      %{"worker" => ^worker, "epoch" => epoch} when is_integer(epoch) ->
        if c["lifecycle_status"] == "in_progress", do: epoch

      _ ->
        nil
    end
  end

  defp stage_caller(%{user_id: id}), do: [caller_user_id: id]
  defp stage_caller(actor), do: caller(actor)

  defp caller(%{token_id: id}), do: [caller_token_id: id]
  defp caller(%{user_id: _id}), do: []

  defp not_ready(doc, worker) do
    body = TasksController.not_ready_arm(doc, worker)
    Map.get(body, :message) || Map.get(body, :reason, "not_ready")
  end

  defp words(reason, surface) do
    token = Params.reason_to_string(reason)

    case Params.criteria_hint(reason, surface) do
      nil -> token
      hint -> token <> ": " <> hint
    end
  end
end
