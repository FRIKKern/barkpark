defmodule BarkparkWeb.DocumentSaveController do
  @moduledoc "Opt-in document and field save protocol (decision 0026)."
  use BarkparkWeb, :controller

  alias Barkpark.Content.{DocumentSaves, Errors, Warnings}
  alias BarkparkWeb.ErrorResponse
  alias BarkparkWeb.Plugs.{DocumentContract, RequireWritePermission}
  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]

  plug DocumentContract

  @uuid ~r/\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/

  def open(conn, _), do: request(conn, :open)
  def settle(conn, _), do: request(conn, :settle)
  def close(conn, _), do: request(conn, :close)

  # Called by both existing write routes after their normal pipeline.
  def write(conn), do: request(conn, :write)

  defp request(conn, action) do
    conn = fetch_query_params(conn)
    path = conn.path_params

    with [] <- get_req_header(conn, "idempotency-key"),
         false <- String.starts_with?(path["doc_id"], "drafts.drafts."),
         true <- conn.query_params == %{},
         {:ok, command} <- parse(action, conn.body_params),
         :ok <- access(conn) do
      Warnings.reset()

      result =
        DocumentSaves.run(
          command,
          path["doc_id"],
          path["type"],
          path["dataset"],
          path["field"],
          [source: :api] ++ scope_opts(conn)
        )

      respond(conn, result, Warnings.drain())
    else
      {:error, :forbidden} -> denied(conn)
      _ -> malformed(conn)
    end
  end

  defp access(conn) do
    token = conn.assigns[:api_token]

    readable =
      cond do
        conn.assigns[:share_writer] == true -> true
        is_nil(token) -> not is_nil(conn.assigns[:current_user])
        "public-read" in token.permissions -> false
        true -> Barkpark.Tenancy.Auth.permits?(token, :read)
      end

    if readable and RequireWritePermission.granted?(conn), do: :ok, else: {:error, :forbidden}
  end

  defp parse(:open, body) when body == %{}, do: {:ok, :open}

  defp parse(action, %{"requestId" => id} = body)
       when action in [:settle, :close] and map_size(body) == 1 do
    if valid_id?(id), do: {:ok, {action, id}}, else: :error
  end

  defp parse(
         :write,
         %{"requestId" => id, "save" => %{"ifRev" => rev, "ops" => ops} = save} = body
       )
       when map_size(body) == 2 and map_size(save) == 2 and is_binary(rev) and rev != "" and
              is_list(ops) and ops != [] do
    if valid_id?(id) and Enum.all?(ops, &(is_map(&1) and is_binary(&1["op"]))),
      do: {:ok, {:write, id, save}},
      else: :error
  end

  defp parse(_, _), do: :error

  defp valid_id?(id), do: is_binary(id) and Regex.match?(@uuid, id)

  def malformed(conn) do
    ErrorResponse.emit_custom(
      conn,
      422,
      "malformed_op",
      "Use the exact save request body without an Idempotency-Key header."
    )
  end

  defp denied(conn),
    do: ErrorResponse.emit_custom(conn, 403, "forbidden", "Read and write access are required.")

  defp respond(conn, {:ok, :closed}, _), do: send_resp(conn, 204, "")

  defp respond(conn, {:ok, {:refused, reason, receipt}}, _) do
    case reason do
      :request_retired ->
        ErrorResponse.emit_custom(conn, 409, "request_retired", "This save was retired.", receipt)

      {:rev_mismatch, _} ->
        env = Errors.to_envelope({:error, reason}, conn)
        ErrorResponse.emit_fields(conn, 412, %{env | details: Map.merge(env.details, receipt)})

      _ ->
        ErrorResponse.emit_custom(conn, 422, "invalid_op", "Cannot apply this batch.", receipt)
    end
  end

  defp respond(conn, {:ok, result}, []), do: json(conn, %{result: result})

  defp respond(conn, {:ok, result}, warnings),
    do: json(conn, %{result: result, warnings: warnings})

  defp respond(conn, {:error, {:capacity, seconds}}, _) do
    conn
    |> put_resp_header("retry-after", Integer.to_string(seconds))
    |> ErrorResponse.emit_custom(429, "save_capacity", "No save slots are free.")
  end

  defp respond(conn, {:error, :request_mismatch}, _),
    do: ErrorResponse.emit_custom(conn, 409, "request_mismatch", "This ID decided another batch.")

  defp respond(conn, {:error, :request_gone}, _),
    do: ErrorResponse.emit_custom(conn, 410, "request_gone", "This save ID is gone.")

  defp respond(conn, {:error, :blocks_type}, _),
    do: ErrorResponse.emit_custom(conn, 422, "invalid_op", "Use the paper or session route.")

  defp respond(conn, {:error, :invalid_field}, _),
    do: ErrorResponse.emit_custom(conn, 422, "invalid_op", "Choose a block-editor field.")

  defp respond(conn, {:error, :forbidden}, _), do: denied(conn)
  defp respond(conn, error, _), do: ErrorResponse.emit(conn, error)
end
