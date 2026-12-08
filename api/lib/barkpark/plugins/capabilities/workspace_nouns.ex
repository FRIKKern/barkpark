defmodule Barkpark.Plugins.Capabilities.WorkspaceNouns do
  @moduledoc false

  alias Barkpark.Plugins.{Enablement, Registry}
  alias Barkpark.Tenancy.{Auth, Workspace}

  def collect({%Workspace{id: workspace_id, archived_at: nil} = workspace, principal})
      when not is_nil(principal) do
    entries =
      for %{name: name, manifest: %{"workspace_capability" => true, "description" => summary}} <-
            Registry.all(),
          do: {name, summary}

    with [_ | _] <- entries,
         :ok <- Auth.authorize(principal, workspace_id, :read) do
      effective = Enablement.effective(workspace)

      for {name, summary} <- Enum.sort(entries), match?(%{enabled: true}, effective[name]) do
        %{"name" => name, "plugin" => name, "summary" => summary}
      end
    else
      _ -> []
    end
  end

  def collect(_workspace_caller), do: []
end
