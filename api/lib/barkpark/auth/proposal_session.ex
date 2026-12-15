defmodule Barkpark.Auth.ProposalSession do
  @moduledoc "Project binding for Studio proposal sessions. A missing project never means all projects."

  alias Barkpark.{Repo, Tenancy}

  def project(workspace_id, opts) do
    case Keyword.fetch(opts, :project_id) do
      :error ->
        case Tenancy.scope_project_id(workspace_id: workspace_id) do
          nil -> {:error, :project_required}
          id -> {:ok, id}
        end

      {:ok, nil} ->
        {:error, :project_required}

      {:ok, id} ->
        with uuid when is_binary(uuid) <- Repo.uuid_or_nil(id),
             %{workspace_id: ^workspace_id} <- Tenancy.get_project_by_id(uuid) do
          {:ok, uuid}
        else
          _ -> {:error, :project_binding}
        end
    end
  end
end
