defmodule BarkparkWeb.Plugs.DocumentContract do
  @moduledoc "Negotiate the document representation independently of the error envelope."

  import Plug.Conn
  alias Barkpark.Content.ContractVersion
  alias BarkparkWeb.{AnonPerspective, ErrorResponse}

  @header "x-bp-contract"

  def init(opts), do: opts

  # A keyed write negotiates before the idempotency plug can replay a receipt.
  def call(%{assigns: %{contract_version: _}} = conn, _opts), do: conn

  def call(conn, _opts) do
    value =
      case get_req_header(conn, @header) do
        [] -> nil
        [value] -> value
        multiple -> multiple
      end

    case ContractVersion.parse(value) do
      {:ok, version} ->
        conn
        |> assign(:contract_version, version)
        |> put_resp_header(@header, if(version == :v0_2, do: "0.2", else: "0.1"))

      {:error, :invalid_contract} = error ->
        ErrorResponse.emit(conn, error)
    end
  end

  # Writes have already passed the route's write permission check, including
  # workspace members authenticated by session.
  def representation(%{method: "POST", assigns: %{contract_version: :v0_2}}), do: :v0_2

  # A public-read token is a site credential, even if it also carries "read".
  def representation(%{assigns: %{contract_version: :v0_2}} = conn) do
    if AnonPerspective.anon_pinned?(conn), do: :v0_1, else: :v0_2
  end

  def representation(_conn), do: :v0_1
end
