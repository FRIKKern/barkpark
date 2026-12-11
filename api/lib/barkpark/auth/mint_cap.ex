defmodule Barkpark.Auth.MintCap do
  @moduledoc """
  The never-escalate cap of `Barkpark.Auth.mint_delegated_token/3`: may
  `actor` hand on `permission`?

  Every permission is literal membership, with one exception. `tasks` is a
  narrowing of `write` (the task verbs and nothing else, gh-36514,
  `BarkparkWeb.Plugs.TasksScope`), so a minter holding `write`, or `admin`,
  which implies it, holds `tasks` too.
  """

  alias Barkpark.Auth
  alias Barkpark.Auth.ApiToken
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  @spec holds?(ApiToken.t(), String.t()) :: boolean()
  def holds?(actor, "tasks"),
    do: Auth.has_permission?(actor, "tasks") or TenancyAuth.permits?(actor, :write)

  def holds?(actor, permission), do: Auth.has_permission?(actor, permission)
end
