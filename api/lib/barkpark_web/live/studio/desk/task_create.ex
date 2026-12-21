defmodule BarkparkWeb.Studio.Desk.TaskCreate do
  @moduledoc """
  Files a task from the desk Tasks sidebar's create form (`Desk.TasksPanel`),
  as the TanStack Studio's `TaskCreate.tsx` (task-33b562b8ee16bb4f).

  It files the task the way `bp task create --publish` does: one batch through
  the mutate door (`Content.apply_mutations/3`), the create of
  `drafts.<id>` and its publish together, so every birth fence and the
  publish wall (`Content.AuthoringWall`: a description, weighted tags that
  name registered `type:tag` documents) still apply. The batch is atomic: a
  refusal writes nothing, so the desk never leaves a draft-only task that
  `bp task ready` and the board cannot see.

  The scope comes from the desk's workspace and project and the principal
  resolved by `TaskWriteGate.check/2`. That principal signs the revision.
  Publish wall refusals use Studio's localized “Publish blocked: %{detail}”
  alert. Other mutation refusals use the API error envelope. The quota checks
  use the same message before filing and just before commit.

  ## Who may

  The panel is a LiveComponent, and a component's event never passes the
  LiveView's hooks. So `file/3` asks `Desk.TaskWriteGate.check/2` at the press,
  which runs every check those hooks run (`LiveScope`'s grant gates, the leave
  question, `Caps`, `QuotaGate` with room for one new document), from the
  plain map `DeskLive` hands the panel (`TaskWriteGate.authz/1`).
  """

  use Gettext, backend: BarkparkWeb.Gettext

  alias Barkpark.Content
  alias Barkpark.Content.Errors
  alias Barkpark.Content.Writer
  alias Barkpark.Repo
  alias BarkparkWeb.ScopeHelpers
  alias BarkparkWeb.Studio.Desk.TaskWriteGate
  alias BarkparkWeb.Studio.QuotaGate
  alias BarkparkWeb.Studio.StudioLive.Shared

  @doc """
  Reviews the task the form describes, if `TaskWriteGate.check/2` passes `authz`
  now. `params` is the form's `"task"` map: `"title"`, `"description"` and
  `"tags"` (`%{"0" => %{"tag", "strength", "rationale"}, ...}`; a row with no
  tag is left out).

  Returns `{:ok, pending}`, `{:error, :title_required}`, or `{:error, words}`
  with the complete message shown in the form alert.
  """
  @spec review(map(), String.t(), map() | nil) ::
          {:ok, map()} | {:error, :title_required | String.t()}
  def review(params, dataset, authz) when is_map(params) and is_binary(dataset) do
    with {:ok, resolved_authz} <- TaskWriteGate.check(authz, :create) do
      if text(params["title"]) == "",
        do: {:error, :title_required},
        else:
          prepare(
            text(params["title"]),
            params,
            dataset,
            ScopeHelpers.scope_opts_from_assigns(resolved_authz)
          )
    end
  end

  defp prepare(title, params, dataset, scope) do
    id = Writer.generate_id("task")

    # Born as a Studio-made task is: kind, open, and the brief `bp task create`
    # composes (`Shared.seed_new_doc_content/1`), which the Tasks plugin's
    # BriefMirror then fills from the description.
    doc =
      "task"
      |> Shared.seed_new_doc_content()
      |> Map.merge(%{"_id" => "drafts." <> id, "_type" => "task", "title" => title})
      |> put_present("description", text(params["description"]))
      |> put_present("tags", tags(params["tags"]))

    opts = [source: :studio, review_create: doc] ++ scope

    case Content.PublishApproval.review(id, "task", dataset, opts) do
      {:ok, review} -> {:ok, %{review: review, doc: doc}}
      {:error, reason} -> {:error, words(reason)}
    end
  end

  @doc "File the frozen create only after a second press and a fresh seat and quota check."
  def file(%{review: review, doc: doc}, dataset, authz) do
    with {:ok, resolved} <- TaskWriteGate.check(authz, :create) do
      write(review, doc, dataset, ScopeHelpers.scope_opts_from_assigns(resolved))
    end
  end

  defp write(review, doc, dataset, scope) do
    id = review.id
    approval = %{"confirm" => true, "review" => review.review}
    publish = %{"id" => id, "type" => "task", "publishApproval" => approval}
    mutations = [%{"create" => doc}, %{"publish" => publish}]
    quota_check = fn -> recheck_quota(scope[:workspace_id]) end

    case Content.apply_mutations(
           mutations,
           dataset,
           [source: :studio, in_transaction: quota_check] ++ scope
         ) do
      {:ok, _} -> {:ok, id}
      {:error, {:error, message}} when is_binary(message) -> {:error, message}
      {:error, reason} -> {:error, words(reason)}
    end
  end

  defp recheck_quota(workspace_id) do
    case QuotaGate.check_after_create(workspace_id) do
      :ok -> :ok
      {:error, _} = refusal -> Repo.rollback(refusal)
    end
  end

  # The form's tag rows, in order; a row with no tag is not a tag. A strength
  # that is not a whole number goes as typed, so the wall names it.
  defp tags(rows) when is_map(rows) do
    rows
    |> Enum.sort_by(fn {key, _} -> index(key) end)
    |> Enum.flat_map(fn {_key, row} -> tag(row) end)
  end

  defp tags(_), do: []

  defp tag(%{} = row) do
    case text(row["tag"]) do
      "" ->
        []

      name ->
        [
          %{
            "tag" => name,
            "strength" => strength(text(row["strength"])),
            "rationale" => text(row["rationale"])
          }
        ]
    end
  end

  defp tag(_), do: []

  defp strength(typed) do
    case Integer.parse(typed) do
      {n, ""} -> n
      _ -> typed
    end
  end

  defp index(key) do
    case Integer.parse(to_string(key)) do
      {n, ""} -> n
      _ -> 0
    end
  end

  defp text(value) when is_binary(value), do: String.trim(value)
  defp text(_), do: ""

  defp put_present(doc, _key, ""), do: doc
  defp put_present(doc, _key, []), do: doc
  defp put_present(doc, key, value), do: Map.put(doc, key, value)

  defp words({code, details}) when code in [:label_spine, :unknown_tag, :duplicate_of] do
    gettext("Publish blocked: %{detail}", detail: Shared.format_wall_details(details))
  end

  defp words(reason) do
    case Errors.to_envelope({:error, reason}) do
      %{message: message} when is_binary(message) and message != "" ->
        message

      %{code: code} ->
        to_string(code)

      _ ->
        inspect(reason)
    end
  end
end
