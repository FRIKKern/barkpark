defmodule BarkparkWeb.Studio.Desk.TaskStatus do
  @moduledoc """
  The desk Tasks sidebar's "Change status" (`Desk.TasksPanel`), as the TanStack
  Studio's `StatusToggle`: a task that is not done becomes Done, a done task
  opens again. It goes through the task verbs, as `bp task` does, never through
  a write of `lifecycle_status` (task-e9d318ece27b4906):

    * Done: the desk claims the task as its own worker (`worker/1`,
      `desk:<principal>`) and closes it `done` on that claim's epoch. A claim
      the desk already holds is used as it is.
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
  `QuotaGate`), so nothing upstream stops a principal whose token was cut to
  read, revoked or expired, or a suspended workspace, after the desk opened. `toggle/4` asks
  `Desk.TaskWriteGate.check/2` at the press, which runs every check those
  hooks run, from the plain map `DeskLive` hands the panel
  (`TaskWriteGate.authz/1`). A refusal comes back in the hooks' own words and
  nothing is read or written.
  """

  alias Barkpark.Content.CallerContext
  alias Barkpark.Content.Document
  alias Barkpark.Content.Errors
  alias Barkpark.Content.DraftId
  alias Barkpark.Tasks
  alias Barkpark.Tasks.Internal
  alias BarkparkWeb.ScopeHelpers
  alias BarkparkWeb.Studio.Caps
  alias BarkparkWeb.Studio.Desk.TaskWriteGate
  alias BarkparkWeb.Studio.Desk.TasksRead
  alias BarkparkWeb.TasksController
  alias BarkparkWeb.TasksController.Params

  @typedoc "Who acts: the desk's worker id, and the API token behind it, if any."
  @type actor :: %{worker: String.t(), token_id: term()}

  @doc """
  The desk's actor for the signed-in principal, or nil when there is none: an
  account is `desk:<user id>`, an API-token session `desk:token-<token id>`.
  """
  @spec actor(map()) :: actor() | nil
  def actor(%{current_user: %{id: id}}) when not is_nil(id),
    do: %{worker: "desk:#{id}", token_id: nil}

  def actor(%{api_token: %{id: id}}) when not is_nil(id),
    do: %{worker: "desk:token-#{id}", token_id: id}

  def actor(_assigns), do: nil

  @doc """
  Turns the task `id` Done, or open again when it is Done, if
  `TaskWriteGate.check/2` passes `authz` now. `opts` are the desk's
  `:dataset`, `:workspace_id` and `:project_id`. Returns `:ok`, or
  `{:error, words}` with the refusal as the API (or the gate) words it.
  """
  @spec toggle(String.t(), actor() | nil, map() | nil, keyword()) :: :ok | {:error, String.t()}
  def toggle(id, actor, authz, opts) do
    if is_nil(actor) do
      {:error, Errors.to_envelope({:error, :unauthorized}).message}
    else
      with :ok <- TaskWriteGate.check(authz, {:change, id}), do: act(id, actor, authz, opts)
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
            if admin?,
              do: change.(),
              else: Internal.with_desk_field_locks(change)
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
    case Tasks.stage(doc.id, "open", caller(actor)) do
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
          if took?, do: release(doc, actor, opts)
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
            dataset: Keyword.fetch!(opts, :dataset)
          ] ++ caller(actor)

        case Tasks.claim_by_id(DraftId.published_id(doc.doc_id), actor.worker, claim_opts) do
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

  # Only the desk's own claim, at the epoch it holds now (a close may move it).
  # The row is read again through `TasksRead.row/2`, held to the desk's scope.
  defp release(doc, actor, opts) do
    with %Document{} = now <- TasksRead.row(doc.doc_id, opts),
         epoch when is_integer(epoch) <- own_epoch(now, actor.worker) do
      Tasks.release(now.id, actor.worker, [observed_epoch: epoch] ++ caller(actor))
    end
  end

  defp caller(%{token_id: nil}), do: []
  defp caller(%{token_id: id}), do: [caller_token_id: id]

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
