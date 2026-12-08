defmodule Barkpark.Plugins.Barkifact.Controller do
  use BarkparkWeb, :controller

  alias Barkpark.Tenancy
  alias Barkpark.Auth.ApiToken
  alias Barkpark.Content.LiveWriteGate
  alias Barkpark.Plugins.Enablement
  alias Barkpark.Plugins.Barkifact.{Input, Store}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias BarkparkWeb.ScopeHelpers

  alias BarkparkWeb.Plugs.{
    AcceptBarkparkVendor,
    ErrorEnvelopeNegotiation,
    PublicRead,
    RateLimit,
    RequireToken,
    RequireWithinQuota,
    ResolveProject,
    ResolveWorkspace,
    TenantLogMetadata
  }

  plug :check_enabled
  plug AcceptBarkparkVendor
  plug :accepts, ["json"]
  plug ErrorEnvelopeNegotiation
  plug RateLimit
  plug RequireToken
  plug PublicRead
  plug ResolveWorkspace
  plug ResolveProject
  plug TenantLogMetadata
  plug :resolve_dataset
  plug :require_write when action in [:create, :update, :delete]
  plug :check_quota when action in [:create, :update, :delete]

  def create(conn, _params) do
    with {:ok, doc} <- Store.publish(conn.assigns.barkifact_scope, conn.body_params) do
      conn |> put_status(:created) |> json(receipt(doc))
    else
      {:error, reason} -> reply_error(conn, reason)
    end
  end

  def index(conn, _params) do
    with {:ok, docs, cursor} <- Store.list(conn.assigns.barkifact_scope, conn.query_params) do
      json(conn, %{barkifacts: Enum.map(docs, &receipt/1), nextCursor: cursor})
    else
      {:error, reason} -> reply_error(conn, reason)
    end
  end

  def show(conn, %{"id" => id}) do
    with {:ok, doc} <- Store.fetch(conn.assigns.barkifact_scope, id) do
      case Map.fetch(conn.query_params, "path") do
        :error -> json(conn, details(doc))
        {:ok, path} -> read_file(conn, doc, path)
      end
    else
      {:error, reason} -> reply_error(conn, reason)
    end
  end

  def update(conn, %{"id" => id}) do
    with {:ok, doc} <- Store.update(conn.assigns.barkifact_scope, id, conn.body_params) do
      json(conn, receipt(doc))
    else
      {:error, reason} -> reply_error(conn, reason)
    end
  end

  def delete(conn, %{"id" => id}) do
    with {:ok, deleted} <- Store.delete(conn.assigns.barkifact_scope, id) do
      json(conn, %{id: deleted.doc_id, rev: deleted.rev, deleted: true})
    else
      {:error, reason} -> reply_error(conn, reason)
    end
  end

  def versions(conn, %{"id" => id}) do
    with {:ok, doc} <- Store.fetch(conn.assigns.barkifact_scope, id) do
      json(conn, %{versions: Store.versions(doc)})
    else
      {:error, reason} -> reply_error(conn, reason)
    end
  end

  def files(conn, %{"id" => id}) do
    with {:ok, doc} <- Store.fetch(conn.assigns.barkifact_scope, id) do
      json(conn, %{files: files_metadata(doc)})
    else
      {:error, reason} -> reply_error(conn, reason)
    end
  end

  defp check_enabled(conn, _opts) do
    workspace = Tenancy.get_workspace_by_slug(conn.path_params["workspace_slug"])

    case workspace && Enablement.effective(workspace)["barkifact"] do
      %{enabled: true} -> conn
      _ -> conn |> reply_error(:not_found) |> halt()
    end
  end

  defp resolve_dataset(conn, _opts) do
    %{api_token: token, current_workspace: workspace, current_project: project} = conn.assigns
    dataset = ApiToken.bound_dataset(token) || "production"

    case Tenancy.get_dataset(project, dataset) do
      nil ->
        conn |> reply_error(:not_found) |> halt()

      resolved ->
        opts = ScopeHelpers.scope_opts(conn)

        assign(conn, :barkifact_scope, %{
          dataset: resolved,
          workspace_id: workspace.id,
          caller: Keyword.fetch!(opts, :caller_context),
          admin: TenancyAuth.authorize(token, workspace.id, :admin) == :ok
        })
    end
  end

  defp require_write(conn, _opts) do
    scope = conn.assigns.barkifact_scope

    with :ok <- TenancyAuth.authorize(conn.assigns.api_token, scope.workspace_id, :write),
         :ok <- LiveWriteGate.check_seat(ScopeHelpers.scope_opts(conn)) do
      conn
    else
      {:error, _} -> conn |> reply_error(:forbidden) |> halt()
    end
  end

  defp check_quota(conn, _opts) do
    # A publish request always writes one document, regardless of extra keys.
    body = conn.body_params

    checked =
      RequireWithinQuota.call(%{conn | body_params: Map.delete(body, "mutations")},
        creates: [{__MODULE__, :create}]
      )

    %{checked | body_params: body}
  end

  defp read_file(conn, doc, path) do
    with true <- Input.valid_path?(path),
         %{"text" => _} = file <- Enum.find(published_files(doc), &(&1["path"] == path)) do
      json(conn, file)
    else
      _ -> reply_error(conn, :not_found)
    end
  end

  defp receipt(doc) do
    %{
      id: doc.doc_id,
      rev: doc.rev,
      title: doc.title,
      description: doc.content["description"],
      icon: doc.content["icon"],
      visibility: doc.content["visibility"] || "private",
      files: files_metadata(doc),
      createdAt: doc.inserted_at,
      updatedAt: doc.updated_at
    }
  end

  defp details(doc) do
    Map.merge(receipt(doc), %{
      entry: doc.content["entry"],
      files: doc.content["files"] || [],
      capabilities: doc.content["capabilities"],
      contract: doc.content["contract"],
      typeRef: doc.content["typeRef"]
    })
  end

  defp files_metadata(doc), do: Enum.map(published_files(doc), &Input.file_metadata/1)

  defp published_files(doc) do
    [Input.entry_file(doc.content["entry"] || "") | doc.content["files"] || []]
  end

  defp reply_error(conn, :not_found) do
    conn |> put_status(:not_found) |> json(%{error: %{code: "not_found", message: "Not found"}})
  end

  defp reply_error(conn, {:invalid, message}) do
    conn
    |> put_status(:unprocessable_entity)
    |> json(%{error: %{code: "invalid_input", message: message}})
  end

  defp reply_error(conn, {:conflict, doc}) do
    body =
      Map.put(receipt(doc), :error, %{
        code: "rev_mismatch",
        message: "ifRev does not match the current revision"
      })

    conn |> put_status(:conflict) |> json(body)
  end

  defp reply_error(conn, reason), do: RequireToken.deny(conn, {:error, reason})
end
