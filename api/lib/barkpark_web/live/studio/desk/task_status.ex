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
  LiveView's hooks, so nothing upstream stops a principal whose token was cut
  to read, or revoked, after the desk opened. `toggle/4` asks
  `Studio.Caps.write_capable_now?/1` at the press, from the plain map of
  authorization assigns `DeskLive` hands the panel (`authz/1`), as
  `SheetGrid` does. A principal without write is refused in the API's words
  and nothing is read or written.
  """

  alias Barkpark.Content.Document
  alias Barkpark.Content.Errors
  alias Barkpark.Content.DraftId
  alias Barkpark.Tasks
  alias BarkparkWeb.Studio.Caps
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

  @authz_keys [:api_token, :current_user, :current_workspace, :current_project, :dataset]

  @doc """
  The authorization slice of `DeskLive`'s assigns, for the panel's `write_authz`
  attr: a plain map of the same terms every render (not a closure, which would
  re-render the panel each time). Nothing in it is a decision; `toggle/4`
  decides from it, freshly, at the press.
  """
  @spec authz(map()) :: map()
  def authz(assigns) when is_map(assigns), do: Map.take(assigns, @authz_keys)

  @doc """
  Turns the task `id` Done, or open again when it is Done, if the principal in
  `authz` may write now. `opts` are the desk's `:dataset`, `:workspace_id` and
  `:project_id`. Returns `:ok`, or `{:error, words}` with the refusal as the
  API words it.
  """
  @spec toggle(String.t(), actor() | nil, map() | nil, keyword()) :: :ok | {:error, String.t()}
  def toggle(id, actor, authz, opts) do
    cond do
      is_nil(actor) -> {:error, Errors.to_envelope({:error, :unauthorized}).message}
      not may_write?(authz) -> {:error, Errors.to_envelope({:error, :forbidden}).message}
      true -> act(id, actor, opts)
    end
  end

  defp may_write?(authz) when is_map(authz), do: Caps.write_capable_now?(authz)
  defp may_write?(_), do: false

  defp act(id, actor, opts) do
    case TasksRead.row(id, opts) do
      nil -> {:error, Params.reason_to_string(:not_found)}
      %Document{} = doc -> if done?(doc), do: reopen(doc, actor), else: finish(doc, actor, opts)
    end
  end

  defp done?(%Document{content: content}), do: (content || %{})["lifecycle_status"] == "done"

  defp reopen(doc, actor) do
    case Tasks.stage(doc.id, "open", caller(actor)) do
      {:ok, _doc} -> :ok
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

        {:error, reason} ->
          if took?, do: release(doc.id, actor)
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
  defp release(task_id, actor) do
    with %Document{} = doc <- Barkpark.Repo.get(Document, task_id),
         epoch when is_integer(epoch) <- own_epoch(doc, actor.worker) do
      Tasks.release(task_id, actor.worker, [observed_epoch: epoch] ++ caller(actor))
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
