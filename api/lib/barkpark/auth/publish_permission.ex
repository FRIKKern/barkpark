defmodule Barkpark.Auth.PublishPermission do
  @moduledoc """
  A token needs both write and publish, or admin, for a public effect.
  Neither a proposal nor a mint date confers publishing authority. Other
  non-writers (shares, tasks, readers) retain their own admission gates.
  User sessions are decided by their seat.
  """

  require Logger

  alias Barkpark.Content.CallerContext

  @type verdict :: :granted | :unchanged | :refused

  @doc "The legacy cutover setting, parsed for boot diagnostics only."
  @spec cutover() :: DateTime.t() | nil
  def cutover do
    case Application.get_env(:barkpark, :publish_permission_cutover) do
      %DateTime{} = at -> at
      raw when is_binary(raw) -> parse(String.trim(raw))
      _ -> nil
    end
  end

  defp parse(raw) do
    case DateTime.from_iso8601(raw) do
      {:ok, at, _offset} ->
        at

      _ ->
        case Date.from_iso8601(raw) do
          {:ok, date} -> DateTime.new!(date, ~T[00:00:00], "Etc/UTC")
          _ -> nil
        end
    end
  end

  @doc "Report malformed legacy configuration at boot without changing permissions."
  @spec warn_if_unparsed() :: :ok
  def warn_if_unparsed do
    raw = Application.get_env(:barkpark, :publish_permission_cutover)

    if not is_nil(raw) and is_nil(cutover()) do
      Logger.warning(
        "[PublishPermission] BARKPARK_PUBLISH_PERMISSION_CUTOVER does not parse " <>
          "(want an ISO 8601 date or a datetime with an offset, e.g. 2027-01-11 or " <>
          "2027-01-11T00:00:00Z). There is NO grace: every token with `write` but " <>
          "not `publish` is draft-only from now on."
      )
    end

    :ok
  end

  @doc "The permission decision is independent of token age and the legacy cutover setting."
  @spec verdict(term(), term(), term()) :: verdict()
  def verdict(perms, _minted_at \\ nil, _now \\ nil)

  def verdict(perms, _, _) when is_list(perms) do
    cond do
      "admin" in perms or ("write" in perms and "publish" in perms) -> :granted
      Enum.any?(~w(write publish propose), &(&1 in perms)) -> :refused
      true -> :unchanged
    end
  end

  def verdict(_, _, _), do: :unchanged

  @spec context_verdict(term()) :: verdict()
  def context_verdict(%CallerContext{principal_type: :api_token, roles: perms}),
    do: verdict(perms)

  def context_verdict(_ctx), do: :unchanged
end
