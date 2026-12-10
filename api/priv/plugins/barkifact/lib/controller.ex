defmodule Barkpark.Plugins.Barkifact.Controller do
  use BarkparkWeb, :controller

  alias Barkpark.{Auth, Tenancy}
  alias Barkpark.Auth.ApiToken
  alias Barkpark.Content.LiveWriteGate
  alias Barkpark.Plugins.Barkifact.{Files, Input, RevisionFile, Store}
  alias Barkpark.Plugins.Enablement
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias Barkpark.Tenancy.Dataset
  alias BarkparkWeb.ScopeHelpers

  alias BarkparkWeb.Plugs.{
    AcceptBarkparkVendor,
    ErrorEnvelopeNegotiation,
    OptionalToken,
    PublicRead,
    RateLimit,
    RequireToken,
    RequireUserSession,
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
  plug :authenticate
  plug PublicRead
  plug ResolveWorkspace
  plug :require_membership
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
        :error -> show_details(conn, doc, conn.assigns.barkifact_scope)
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
    with {:ok, versions} <- Store.versions(conn.assigns.barkifact_scope, id) do
      json(conn, %{versions: versions})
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

  def revision_file(conn, %{"id" => id, "rev" => rev, "path" => path}) do
    scope = conn.assigns.barkifact_scope
    path = Enum.join(path, "/")

    with true <- Input.valid_path?(path),
         {:ok, content} <- Store.revision_content(scope, id, rev),
         %{} = file <- file_at(content, path),
         {:ok, streamed} <- RevisionFile.send(conn, file, scope) do
      streamed
    else
      {:error, reason} -> reply_error(conn, reason)
      _ -> reply_error(conn, :not_found)
    end
  end

  defp check_enabled(conn, _opts) do
    workspace = Tenancy.get_workspace_by_slug(conn.path_params["workspace_slug"])

    case workspace && Enablement.effective(workspace)["barkifact"] do
      %{enabled: true} -> conn
      _ -> conn |> reply_error(:not_found) |> halt()
    end
  end

  defp authenticate(conn, _opts) do
    # The dataset selector lives in the query string. OptionalToken checks and
    # fills token bindings using conn.params, where the body normally wins.
    params =
      Map.merge(Map.delete(conn.params, "dataset"), Map.take(conn.query_params, ["dataset"]))

    case OptionalToken.call(%{conn | params: params}, []) do
      %Plug.Conn{halted: true} = conn ->
        conn

      %{assigns: %{api_token: %ApiToken{} = token}} = conn ->
        _ = Auth.touch_last_used(token)
        conn

      conn ->
        # ScopeHelpers builds the caller context after workspace resolution.
        conn
        |> fetch_session()
        |> RequireUserSession.call([])
        |> assign(:caller_context, nil)
    end
  end

  # This API requires membership. ResolveWorkspace also admits grant holders.
  defp require_membership(%{assigns: %{api_token: %ApiToken{}}} = conn, _opts), do: conn
  defp require_membership(%{assigns: %{member_user: true}} = conn, _opts), do: conn

  defp require_membership(conn, _opts),
    do: RequireToken.deny(conn, {:error, :forbidden_membership})

  defp resolve_dataset(conn, _opts) do
    %{current_workspace: workspace, current_project: project} = conn.assigns
    dataset = conn.params["dataset"] || "production"

    with true <- Dataset.valid_slug?(dataset),
         %Dataset{} = resolved <- Tenancy.get_dataset(project, dataset) do
      opts = ScopeHelpers.scope_opts(conn)

      assign(conn, :barkifact_scope, %{
        dataset: resolved,
        workspace_id: workspace.id,
        caller: Keyword.fetch!(opts, :caller_context),
        admin: TenancyAuth.authorize(principal(conn), workspace.id, :admin) == :ok
      })
    else
      _ -> conn |> reply_error(:not_found) |> halt()
    end
  end

  defp principal(conn), do: conn.assigns[:api_token] || conn.assigns[:current_user]

  defp require_write(conn, _opts) do
    scope = conn.assigns.barkifact_scope

    with :ok <- TenancyAuth.authorize(principal(conn), scope.workspace_id, :write),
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

  defp show_details(conn, doc, scope) do
    case Files.read(Input.index_file(doc.content) || %{}, scope) do
      {:ok, %{"text" => entry}} -> json(conn, details(doc, entry))
      {:error, :storage_unavailable} -> reply_error(conn, :storage_unavailable)
      _ -> reply_error(conn, :not_found)
    end
  end

  defp read_file(conn, doc, path) do
    with true <- Input.valid_path?(path),
         %{} = file <- Enum.find(published_files(doc), &(&1["path"] == path)),
         {:ok, file} <- Files.read(file, conn.assigns.barkifact_scope) do
      json(conn, file)
    else
      {:error, :storage_unavailable} -> reply_error(conn, :storage_unavailable)
      _ -> reply_error(conn, :not_found)
    end
  end

  defp file_at(content, "index.html"), do: Input.index_file(content)

  defp file_at(content, path),
    do: Enum.find(Input.additional_files(content), &(&1["path"] == path))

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

  # Asset entries list their metadata only; their bytes are read by path.
  defp details(doc, entry) do
    Map.merge(receipt(doc), %{
      entry: entry,
      files: Enum.map(Input.additional_files(doc.content), &Map.delete(&1, "assetRef")),
      capabilities: doc.content["capabilities"],
      contract: doc.content["contract"],
      typeRef: doc.content["typeRef"]
    })
  end

  defp files_metadata(%{entry_size: size, content: %{"files" => files}}),
    do: [Input.entry_metadata(size) | files]

  defp files_metadata(doc), do: Enum.map(published_files(doc), &Input.file_metadata/1)

  defp published_files(doc) do
    index = Input.index_file(doc.content) || Input.entry_file("")
    [index | Input.additional_files(doc.content)]
  end

  defp reply_error(conn, :not_found) do
    conn |> put_status(:not_found) |> json(%{error: %{code: "not_found", message: "Not found"}})
  end

  defp reply_error(conn, {:invalid, message}) do
    conn
    |> put_status(:unprocessable_entity)
    |> json(%{error: %{code: "invalid_input", message: message}})
  end

  defp reply_error(conn, {:limit, status, code, message}) do
    conn |> put_status(status) |> json(%{error: %{code: code, message: message}})
  end

  defp reply_error(conn, :storage_unavailable) do
    conn
    |> put_status(:service_unavailable)
    |> json(%{error: %{code: "storage_unavailable", message: "File storage is unavailable"}})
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
