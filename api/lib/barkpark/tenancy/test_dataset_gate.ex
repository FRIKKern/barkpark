defmodule Barkpark.Tenancy.TestDatasetGate do
  @moduledoc """
  Additional authorization for server-designated test datasets. The caller
  must still check ordinary permissions and supply the resolved dataset and
  authenticated actor. Never derive actor atoms from request parameters.

  `:session_csrf` means a verified browser session that passed CSRF checks.
  `:b3_propose` is a verified proposal agent. For G, pass the verified token
  row. Server configuration pins both the dedicated credential and its owner
  in `:barkpark, :test_dataset_g_approver` as `%{token_id: id, user_id: uid}`.
  An absent binding, another token owned by G or a bare class name grants
  nothing.
  """

  alias Barkpark.Auth.ApiToken
  alias Barkpark.Tenancy.Dataset

  @forbidden {:error, :test_dataset_forbidden}

  @spec check(Dataset.t(), term(), term()) :: :ok | {:error, :test_dataset_forbidden}
  def check(%Dataset{test_dataset: false}, _actor, _action), do: :ok

  def check(%Dataset{test_dataset: true}, :session_csrf, action)
      when action in [:write, :publish, :propose],
      do: :ok

  def check(%Dataset{test_dataset: true}, :b3_propose, :propose), do: :ok

  def check(
        %Dataset{test_dataset: true},
        %ApiToken{
          __meta__: %{state: :loaded},
          kind: "api",
          id: id,
          owner_user_id: uid,
          self_minted: false,
          revoked_at: nil
        },
        action
      )
      when action in [:approve, :publish] and is_binary(id) and id != "" and
             is_binary(uid) and uid != "" do
    case Application.get_env(:barkpark, :test_dataset_g_approver) do
      %{token_id: ^id, user_id: ^uid} -> :ok
      _ -> @forbidden
    end
  end

  def check(_dataset, _actor, _action), do: @forbidden
end
