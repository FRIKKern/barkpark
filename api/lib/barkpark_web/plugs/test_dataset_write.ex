defmodule BarkparkWeb.Plugs.TestDatasetWrite do
  @moduledoc """
  Check dataset writes after credential and CSRF verification, before dispatch.
  A browser account cookie and a login bearer can resolve to the same user.
  Only the cookie branch of RequireBearerOrSessionToken verifies CSRF.
  """

  alias Barkpark.Content.WriteScope
  alias Barkpark.Tenancy
  alias Barkpark.Tenancy.{Dataset, TestDatasetGate}
  alias BarkparkWeb.{ErrorResponse, MutateController, SanityActionsController, ScopeHelpers}

  @spec check(Plug.Conn.t()) :: :ok | {:error, :test_dataset_forbidden}
  def check(%{method: method}) when method in ~w(GET HEAD OPTIONS), do: :ok

  def check(%{path_params: %{"dataset" => slug}} = conn) when is_binary(slug) do
    case write_scope(conn) do
      {:ok, {_, project_id}} when is_binary(project_id) ->
        case Tenancy.get_dataset(project_id, slug) do
          # Writes can auto-create a new slug. It defaults to an ordinary dataset.
          nil -> :ok
          %Dataset{test_dataset: false} -> :ok
          dataset -> TestDatasetGate.check(dataset, actor(conn), action(conn))
        end

      # Projectless workspaces have no datasets. An ambiguous flat write
      # retains the controller's own workspace_scope_required response.
      {:ok, {_, nil}} ->
        :ok

      {:error, :workspace_scope_required} ->
        :ok

      _ ->
        {:error, :test_dataset_forbidden}
    end
  end

  def check(_conn), do: :ok

  def refuse(conn) do
    ErrorResponse.emit_custom(
      conn,
      403,
      "test_dataset_forbidden",
      "This credential cannot perform that action on a test dataset."
    )
  end

  # Flat mutations with an unbound bearer infer the caller's sole workspace
  # in MutateController. Its project can differ from AssignDefaultScope's.
  defp write_scope(
         %{path_info: ["v1", "data", "mutate", _], assigns: %{api_token: %{workspace_id: nil}}} =
           conn
       ) do
    conn
    |> ScopeHelpers.scope_opts()
    |> Keyword.take([:caller_context])
    |> WriteScope.resolve_write_scope()
  end

  defp write_scope(%{assigns: %{current_project: %Tenancy.Project{} = project}}),
    do: {:ok, {project.workspace_id, project.id}}

  defp write_scope(conn), do: WriteScope.resolve_write_scope(ScopeHelpers.scope_opts(conn))

  defp actor(%{assigns: %{api_token: %Barkpark.Auth.ApiToken{token_class: "b3_propose"}}}),
    do: :b3_propose

  defp actor(%{assigns: %{api_token: token}}) when not is_nil(token), do: token

  defp actor(%{
         assigns: %{
           current_user: %Barkpark.Accounts.User{},
           current_user_via: :cookie,
           session_csrf_verified: true
         }
       }),
       do: :session_csrf

  defp actor(_conn), do: nil

  # Only a pure publish batch may use the approver credential. A combined
  # write-and-publish, a mixed batch or another route always requires write.
  defp action(conn) do
    case Phoenix.Router.route_info(
           conn.private.phoenix_router,
           conn.method,
           conn.request_path,
           conn.host
         ) do
      %{plug: BarkparkWeb.ProposalController, plug_opts: :propose} ->
        :propose

      %{plug: MutateController, plug_opts: :review} ->
        :publish

      %{plug: MutateController} ->
        batch_action(conn.params["mutations"], fn
          %{"publish" => %{}} = op when map_size(op) == 1 -> true
          _ -> false
        end)

      %{plug: SanityActionsController} ->
        batch_action(
          conn.params["actions"],
          &match?(%{"actionType" => "sanity.action.document.publish"}, &1)
        )

      _ ->
        :write
    end
  end

  defp batch_action([_ | _] = operations, publish?) do
    if Enum.all?(operations, publish?), do: :publish, else: :write
  end

  defp batch_action(_, _), do: :write
end
