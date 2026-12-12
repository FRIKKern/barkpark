defmodule Barkpark.Auth.PublishPermission do
  @moduledoc """
  `publish` is its own token permission (gh-36046, task-4f082ff5816ec558).

  Before this, `write` implied publish: any token that could write a draft
  could also publish, unpublish and delete a published document. Now a token
  needs `publish` (or `admin`, which implies it) to change what readers see.
  A token holding `write` without `publish` is draft-only, the token twin of
  the `contributor` seat.

  This module only ever TAKES AWAY from a token that holds `write`. A token
  without `write` (a share-edit token, a `tasks` token, a read token) is
  unchanged here: its write gate already decided what it may do. A user
  session carries no token permissions and is decided by its seat alone.

  ## The cutover

  Tokens minted before the cutover keep publishing until it passes, and each
  such publish carries a `publish_permission_deprecated` warning in the
  response (`Barkpark.Content.Warnings`). From the cutover on they get the
  normal 403 `publish_not_permitted`.

  The date is `config :barkpark, :publish_permission_cutover`: 2027-01-11T00:00:00Z
  by default (`config/config.exs`), overridden in `config/runtime.exs` by
  `BARKPARK_PUBLISH_PERMISSION_CUTOVER`, an ISO 8601 date (midnight UTC) or
  datetime. With no date configured, or one that does not parse, there is no
  grace: the check fails closed.

  The one predicate that asks this is `Barkpark.Tenancy.Auth.publish_refused?/2`,
  so every publish door that already refused a contributor seat refuses a
  draft-only token the same way.
  """

  import Ecto.Query, only: [from: 2]

  require Logger

  alias Barkpark.Auth.ApiToken
  alias Barkpark.Content.CallerContext
  alias Barkpark.Repo
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  @warning_code "publish_permission_deprecated"

  @typedoc """
  `:granted` — holds `publish` or `admin`. `:unchanged` — holds no `write`, so
  this rule says nothing. `:grace` — `write` only, minted before the cutover,
  and the cutover has not passed. `:refused` — `write` only, past the grace.
  """
  @type verdict :: :granted | :unchanged | :grace | :refused

  @doc "The configured cutover, or nil (no grace)."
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

  @doc """
  Warn at boot when a cutover is configured but does not parse. The check
  then fails closed: every `write` token without `publish` is draft-only
  from this boot on, so an operator's typo must not pass in silence.
  """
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

  @doc """
  `perms` plus `publish` when `minter` may publish in `workspace_id` in its own
  right, for a mint whose token acts for its minter (the Studio chat loopback).

  A token minter needs `publish` or `admin`; a `write`-only one in its grace
  hands on nothing, since the token it mints sits in the same grace. A user
  minter needs no token permission. Either is refused in a draft-only seat.
  """
  @spec with_minter_publish([String.t()], term(), term()) :: [String.t()]
  def with_minter_publish(perms, minter, workspace_id) when is_list(perms) do
    if minter_publishes?(minter, workspace_id), do: perms ++ ["publish"], else: perms
  end

  defp minter_publishes?(%ApiToken{} = token, workspace_id) do
    ctx = CallerContext.from_token(token)
    context_verdict(ctx) == :granted and not TenancyAuth.publish_refused?(ctx, workspace_id)
  end

  defp minter_publishes?(%Barkpark.Accounts.User{id: uid}, workspace_id) when is_binary(uid) do
    ctx = CallerContext.from_user(uid, load_grants: false)
    not TenancyAuth.publish_refused?(ctx, workspace_id)
  end

  defp minter_publishes?(_minter, _workspace_id), do: false

  @doc """
  The verdict for a token's `permissions` and the time it was minted.

  `minted_at` nil means the row could not be read (a context built in code
  with no stored token). It is judged by the date alone, so it never fares
  better than a stored token minted today.
  """
  @spec verdict(term(), DateTime.t() | NaiveDateTime.t() | nil, DateTime.t()) :: verdict()
  def verdict(perms, minted_at, now \\ DateTime.utc_now())

  def verdict(perms, minted_at, now) when is_list(perms) do
    case by_permissions(perms) do
      :write_only -> if grace?(minted_at, now), do: :grace, else: :refused
      other -> other
    end
  end

  def verdict(_perms, _minted_at, _now), do: :unchanged

  @doc """
  The verdict for a caller context. Only a token principal is judged; a
  user session or an anonymous caller is `:unchanged`. Reads the token's
  mint time only when the permissions alone cannot decide.
  """
  @spec context_verdict(term()) :: verdict()
  def context_verdict(%CallerContext{
        principal_type: :api_token,
        token_id: id,
        roles: perms
      })
      when is_list(perms) do
    case by_permissions(perms) do
      :write_only -> verdict(perms, minted_at(id))
      other -> other
    end
  end

  def context_verdict(_ctx), do: :unchanged

  @doc """
  Queue the deprecation warning once per response. It rides the success
  body's `warnings` list on every route that drains `Content.Warnings`
  (mutate, Sanity actions, document ops, ingest).
  """
  @spec warn() :: :ok
  def warn do
    queued? =
      case Barkpark.Content.Warnings.snapshot() do
        entries when is_list(entries) -> Enum.any?(entries, &(&1[:code] == @warning_code))
        _ -> false
      end

    if queued?, do: :ok, else: Barkpark.Content.Warnings.put(@warning_code, message(), "warning")
  end

  @doc "The warning code, for tests and clients."
  @spec warning_code() :: String.t()
  def warning_code, do: @warning_code

  defp message do
    date = if at = cutover(), do: DateTime.to_iso8601(at), else: "now"

    "This token publishes because it was minted before publish became its own " <>
      "permission. From #{date} a token needs `publish` (or `admin`) to publish, " <>
      "unpublish or delete a published document. Mint a successor with " <>
      "`bp token create <label> --permissions read,write,publish`."
  end

  defp by_permissions(perms) do
    cond do
      "admin" in perms or "publish" in perms -> :granted
      "write" in perms -> :write_only
      true -> :unchanged
    end
  end

  defp grace?(minted_at, now) do
    case cutover() do
      nil -> false
      at -> DateTime.compare(now, at) == :lt and minted_before?(minted_at, at)
    end
  end

  defp minted_before?(nil, _at), do: true
  defp minted_before?(%DateTime{} = m, at), do: DateTime.compare(m, at) == :lt

  defp minted_before?(%NaiveDateTime{} = m, at),
    do: minted_before?(DateTime.from_naive!(m, "Etc/UTC"), at)

  defp minted_at(id) do
    case Repo.uuid_or_nil(id) do
      nil ->
        nil

      uuid ->
        Repo.one(
          from t in "api_tokens", where: t.id == type(^uuid, :binary_id), select: t.inserted_at
        )
    end
  end
end
