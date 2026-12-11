defmodule BarkparkWeb.TasksController.OverrideGate do
  @moduledoc """
  Task overrides require the `admin` permission (gh-36513).

  An override is a request field that lets a caller past one of the task
  evidence gates: closing someone else's claim, closing over unmet criteria,
  closing without telling an outside reporter, closing done with no artifact,
  claiming a row with no criteria, overriding the claim's execution policy, or
  stamping a merge-gated criterion met. Each override already needs a written
  reason. Until this module, that reason was the only check: any bearer that
  could write tasks (`["read", "write"]`) could use every override.

  Now a non-blank override needs `Barkpark.Auth.has_permission?(token, "admin")`.
  Without it the route answers `403 override_requires_admin`, before it looks up
  the task, so nothing is written. With it the route behaves exactly as before.
  A request that sends no override is not affected, whatever its token. Cancel
  needs no override (every close gate exempts it by name), so it is unchanged.

  ADDING AN OVERRIDE: put its wire field under its route in `@fields`, and call
  `check/3` from that route. `override_gate_census_test.exs` reads the tasks
  controller and the `Barkpark.Tasks` modules for override fields and option
  keys, and fails on any that is not listed here.
  """

  alias Barkpark.Auth
  alias BarkparkWeb.TasksController.Params

  @code "override_requires_admin"

  # Route (the controller action) => the wire fields that are overrides on it.
  # `claim` is the queue claim (POST /v1/tasks/claim); `claim_by_id` is the
  # targeted claim (POST /v1/tasks/:doc_id/claim), which is also the re-claim
  # that renews a held lease.
  @fields %{
    claim: ["execution_policy_override"],
    claim_by_id: ["criteria_unstated_override", "execution_policy_override"],
    close: ["holder_override", "criteria_override", "ack_override", "close_reason_override"],
    stamp: ["merge_gated"]
  }

  @doc "The error code a refused override answers with."
  @spec code() :: String.t()
  def code, do: @code

  @doc "Every gated route with its override fields."
  @spec fields() :: %{atom() => [String.t()]}
  def fields, do: @fields

  @doc "The override fields of one route."
  @spec fields(atom()) :: [String.t()]
  def fields(route), do: Map.fetch!(@fields, route)

  @doc """
  `:ok` when the request sends no override, or its bearer has `admin`.
  Otherwise `{:error, :override_requires_admin, fields}`, naming the overrides
  it sent.
  """
  @spec check(Plug.Conn.t(), atom(), map()) ::
          :ok | {:error, :override_requires_admin, [String.t()]}
  def check(conn, route, params) do
    case requested(route, params) do
      [] -> :ok
      sent -> if admin?(conn), do: :ok, else: {:error, :override_requires_admin, sent}
    end
  end

  @doc "The override fields this request sends with a non-blank value, in `@fields` order."
  @spec requested(atom(), map()) :: [String.t()]
  def requested(route, params) when is_map(params) do
    route |> fields() |> Enum.filter(&sent?(&1, params))
  end

  @doc "The 403 for a refused override, in the shared v1 error envelope."
  @spec refuse(Plug.Conn.t(), atom(), [String.t()]) :: Plug.Conn.t()
  def refuse(conn, route, sent) do
    BarkparkWeb.ErrorResponse.emit_custom(
      conn,
      :forbidden,
      @code,
      "#{Enum.join(sent, ", ")} is an override, and overrides need a token with the admin " <>
        "permission. This token does not have it. Nothing was written.",
      %{fields: sent, route: Atom.to_string(route), permission: "admin"},
      "Send the request without the override and meet the gate it skips, or ask a lead " <>
        "whose token has the admin permission to send it."
    )
  end

  # A field is sent when it carries a value the route would act on. The stamp
  # override reuses the stamp's own reader, so its off spellings ("false",
  # "no", "off", "0") are not an override here either.
  defp sent?("merge_gated", params) do
    case Params.stamp_merge_gated(params) do
      {:ok, nil} -> false
      _ -> true
    end
  end

  # The targeted claim also reads this one nested under `set`, and takes the
  # top-level value first, exactly as the controller does.
  defp sent?("criteria_unstated_override" = field, params) do
    nested =
      case Map.get(params, "set") do
        %{} = set -> Map.get(set, field)
        _ -> nil
      end

    present?(Map.get(params, field) || nested)
  end

  defp sent?(field, params), do: present?(Map.get(params, field))

  defp present?(nil), do: false
  defp present?(false), do: false
  defp present?(v) when is_binary(v), do: String.trim(v) != ""
  defp present?(v) when is_map(v), do: map_size(v) > 0
  defp present?(v) when is_list(v), do: v != []
  defp present?(_), do: true

  defp admin?(conn) do
    case conn.assigns[:api_token] do
      %{} = token -> Auth.has_permission?(token, "admin")
      _ -> false
    end
  end
end
