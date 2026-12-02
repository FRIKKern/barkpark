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

  The scope is the desk's own (`ScopeHelpers.scope_opts_from_assigns/1`, from
  `DeskLive`): its workspace, project and dataset, and the caller who signs
  the revision. A refusal comes back in the API's words
  (`Content.Errors.to_envelope/1`).

  ## Who may

  The panel is a LiveComponent, and a component's event never passes the
  LiveView's hooks. So `file/4` asks `Studio.Caps.write_capable_now?/1` at the
  press, from the plain map of authorization assigns `DeskLive` hands the panel
  (`authz/1`), as `SheetGrid` does: a token cut to read, or revoked, after the
  desk opened files nothing.
  """

  alias Barkpark.Content
  alias Barkpark.Content.Errors
  alias Barkpark.Content.Writer
  alias BarkparkWeb.Studio.Caps
  alias BarkparkWeb.Studio.StudioLive.Shared

  @authz_keys [:api_token, :current_user, :current_workspace, :current_project, :dataset]

  @doc """
  The authorization slice of `DeskLive`'s assigns, for the panel's `write_authz`
  attr: a plain map of the same terms every render. `file/4` decides from it,
  freshly, at the press.
  """
  @spec authz(map()) :: map()
  def authz(assigns) when is_map(assigns), do: Map.take(assigns, @authz_keys)

  @doc """
  Files the task the form describes, if the principal in `authz` may write now. `params` is the form's `"task"` map:
  `"title"`, `"description"` and `"tags"` (`%{"0" => %{"tag", "strength",
  "rationale"}, ...}`; a row with no tag is left out). `scope` is the desk's
  write scope.

  Returns `{:ok, doc_id}`, `{:error, :title_required}`, or `{:error, words}`
  with the refusal as the API words it.
  """
  @spec file(map(), String.t(), keyword(), map() | nil) ::
          {:ok, String.t()} | {:error, :title_required | String.t()}
  def file(params, dataset, scope, authz) when is_map(params) and is_binary(dataset) do
    cond do
      not (is_map(authz) and Caps.write_capable_now?(authz)) -> {:error, words(:forbidden)}
      text(params["title"]) == "" -> {:error, :title_required}
      true -> write(text(params["title"]), params, dataset, scope)
    end
  end

  defp write(title, params, dataset, scope) do
    id = Writer.generate_id("task")

    # Born as a Studio-made task is: kind, open, and the brief `bp task create`
    # composes (`Shared.seed_new_doc_content/1`), which the Tasks plugin's
    # BriefMirror then fills from the description.
    doc =
      "task"
      |> Shared.seed_new_doc_content()
      |> Map.merge(%{"_id" => "drafts." <> id, "type" => "task", "title" => title})
      |> put_present("description", text(params["description"]))
      |> put_present("tags", tags(params["tags"]))

    mutations = [%{"create" => doc}, %{"publish" => %{"id" => id, "type" => "task"}}]

    case Content.apply_mutations(mutations, dataset, [source: :studio] ++ scope) do
      {:ok, _} -> {:ok, id}
      {:error, reason} -> {:error, words(reason)}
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

  # The envelope's message, and the rule its details name (the label spine's
  # field rule), as `/v1/data/mutate` sends them.
  defp words(reason) do
    case Errors.to_envelope({:error, reason}) do
      %{message: message} = env when is_binary(message) and message != "" ->
        case rule(Map.get(env, :details)) do
          nil -> message
          rule -> message <> ": " <> rule
        end

      %{code: code} ->
        to_string(code)

      _ ->
        inspect(reason)
    end
  end

  defp rule(%{rule: rule}) when is_binary(rule), do: rule
  defp rule(%{"rule" => rule}) when is_binary(rule), do: rule
  defp rule(_details), do: nil
end
