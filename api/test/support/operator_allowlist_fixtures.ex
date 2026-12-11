defmodule Barkpark.OperatorAllowlistFixtures do
  @moduledoc """
  Put a token on the platform operator allowlist for one test
  (`BarkparkWeb.Plugs.RequirePlatformOperator.listed?/1`), the way a
  provisioned instance lists the stored admin credential on
  `BARKPARK_OPERATOR_TOKEN_IDS`. The previous list comes back on exit.

  The allowlist is node-global Application env, so a caller must be
  `async: false`.
  """

  import ExUnit.Callbacks, only: [on_exit: 1]

  alias Barkpark.Auth

  @doc "List `token` (a raw bearer or an `%ApiToken{}`) by its row id until the test exits."
  @spec list_operator!(binary() | %{id: binary()}) :: :ok
  def list_operator!(raw) when is_binary(raw) do
    {:ok, token} = Auth.verify_token(raw)
    list_operator!(token)
  end

  def list_operator!(%{id: id}) when is_binary(id) do
    prev = Application.get_env(:barkpark, :operator_token_ids)
    Application.put_env(:barkpark, :operator_token_ids, [id | List.wrap(prev)])

    on_exit(fn ->
      if is_nil(prev),
        do: Application.delete_env(:barkpark, :operator_token_ids),
        else: Application.put_env(:barkpark, :operator_token_ids, prev)
    end)
  end
end
