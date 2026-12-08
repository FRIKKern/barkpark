defmodule Barkpark.Plugins.Capabilities.WorkspaceNouns do
  @moduledoc false

  alias Barkpark.Plugins.Enablement
  alias Barkpark.Tenancy.{Auth, Workspace}

  def collect(plugins, workspace_caller) do
    entries =
      for %{name: name, manifest: %{"workspace_capability" => true} = manifest} <-
            plugins,
          do: {name, manifest["description"]}

    effective = authorized_enablement(entries, workspace_caller)

    {visible, hidden} =
      Enum.split_with(entries, fn {name, _} -> match?(%{enabled: true}, effective[name]) end)

    nouns =
      for {name, summary} <- Enum.sort(visible), is_binary(summary) do
        %{"name" => name, "plugin" => name, "summary" => summary}
      end

    {nouns, Enum.map(hidden, &elem(&1, 0))}
  end

  defp authorized_enablement(
         [_ | _],
         {%Workspace{id: id, archived_at: nil} = workspace, principal}
       )
       when not is_nil(principal) do
    if Auth.authorize(principal, id, :read) == :ok do
      Enablement.effective(workspace)
    else
      %{}
    end
  end

  defp authorized_enablement(_entries, _workspace_caller), do: %{}
end
