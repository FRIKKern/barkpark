defmodule BarkparkCloud.PlatformAdmins do
  @moduledoc """
  Platform-admin status: the ONE definition behind `/v1/me`'s
  `platform_operator` boolean and every `Auth.require_platform_operator/2`
  route (`/v1/operator/*`).

  The source is a USER-ID allowlist, `PLATFORM_ADMIN_USER_IDS` (comma-separated
  user UUIDs; entries are trimmed and blanks dropped), parsed in `runtime.exs`
  into `config :barkpark_cloud, :platform_admin_user_ids`. A user is a platform
  admin iff their `id` is on that list. Nothing else grants it: not a team role,
  not an email address.

  ## Arming

    * ids set → exactly those users.
    * the id list is set but holds no valid UUID → armed with NOBODY (fail
      closed); `boot_warnings/0` counts the ignored entries.
    * ids unset, `PLATFORM_ADMIN_EMAILS` set → NOBODY. The email list is no
      longer read for authorization; `boot_warnings/0` says so once at boot.
    * neither set → NOBODY. `/v1/me` reports `platform_operator: false` for
      every user and every `/v1/operator/*` route answers 403 with
      `allowlist: "unconfigured"`. That is the same behaviour an unset list had
      before.

  The legacy `:platform_admin_emails` key is still parsed from
  `PLATFORM_ADMIN_EMAILS`, only so the boot warning can fire. No code path
  reads it to decide anything.

  ## Bootstrapping

  `mix barkpark_cloud.create_admin` prints the new user's id; put it in
  `PLATFORM_ADMIN_USER_IDS` and restart the control plane.
  """

  require Logger

  alias BarkparkCloud.Accounts.User
  alias BarkparkCloud.Repo

  import Ecto.Query, only: [from: 2]

  # The canonical TEXT form only. `Ecto.UUID.cast/1` is not used to validate:
  # it also accepts any 16-byte string as a raw binary UUID, so a 16-character
  # typo would become some other id.
  @uuid ~r/\A[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\z/

  @doc """
  Parse a raw env value into its entries: comma-split, each trimmed, blanks
  dropped. `nil` (unset) is `[]`. Validation is `user_ids/0`'s job, so an
  invalid-only list stays a non-empty, armed list here.
  """
  @spec parse_env(String.t() | nil) :: [String.t()]
  def parse_env(nil), do: []

  def parse_env(raw) when is_binary(raw) do
    raw
    |> String.split(",")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  @doc """
  `{:ok, lowercase_id}` for a user id in the hyphenated text form, else
  `:error`.
  """
  @spec normalize_id(term()) :: {:ok, String.t()} | :error
  def normalize_id(entry) when is_binary(entry) do
    if Regex.match?(@uuid, entry), do: {:ok, String.downcase(entry)}, else: :error
  end

  def normalize_id(_), do: :error

  @doc "The configured entries, as parsed (valid or not)."
  @spec configured_entries() :: [String.t()]
  def configured_entries do
    :barkpark_cloud
    |> Application.get_env(:platform_admin_user_ids, [])
    |> List.wrap()
    |> Enum.filter(&is_binary/1)
  end

  @doc """
  The valid admin user ids, lowercase and de-duplicated. Entries that are not
  UUIDs are dropped, so a list of only invalid entries is `[]`.
  """
  @spec user_ids() :: [String.t()]
  def user_ids do
    configured_entries()
    |> Enum.flat_map(fn entry ->
      case normalize_id(entry) do
        {:ok, id} -> [id]
        :error -> []
      end
    end)
    |> Enum.uniq()
  end

  @doc "Whether any valid admin id is configured."
  @spec any?() :: boolean()
  def any?, do: user_ids() != []

  @doc """
  Whether `user` is a platform admin: their id is on the id allowlist. Anything
  that is not a `%User{}` with an id is `false`.
  """
  @spec admin?(term()) :: boolean()
  def admin?(%User{id: id}) when is_binary(id) do
    case normalize_id(id) do
      {:ok, id} -> id in user_ids()
      :error -> false
    end
  end

  def admin?(_), do: false

  @doc """
  The stored emails of the id-listed users that exist, in list order. A
  RECIPIENT list for operator mail, derived from the id allowlist. It is never
  used to decide who is an admin; use `admin?/1` for that.
  """
  @spec emails() :: [String.t()]
  def emails do
    case user_ids() do
      [] ->
        []

      ids ->
        found = Map.new(Repo.all(from(u in User, where: u.id in ^ids, select: {u.id, u.email})))

        ids
        |> Enum.flat_map(fn id -> List.wrap(Map.get(found, id)) end)
        |> Enum.uniq()
    end
  end

  @doc """
  The boot-time configuration warnings, as text. Never names an address or id;
  only counts and variable names.
  """
  @spec boot_warnings() :: [String.t()]
  def boot_warnings do
    entries = configured_entries()
    legacy = :barkpark_cloud |> Application.get_env(:platform_admin_emails, []) |> List.wrap()
    invalid = Enum.count(entries, &(normalize_id(&1) == :error))

    cond do
      entries == [] and legacy != [] ->
        [
          "PLATFORM_ADMIN_EMAILS is no longer used for authorization; set PLATFORM_ADMIN_USER_IDS"
        ]

      invalid > 0 ->
        [
          "PLATFORM_ADMIN_USER_IDS has #{invalid} entr#{if invalid == 1, do: "y", else: "ies"} " <>
            "that #{if invalid == 1, do: "is not a user id", else: "are not user ids"}; ignored"
        ]

      true ->
        []
    end
  end

  @doc "Log `boot_warnings/0`, once each. Returns the warnings."
  @spec warn_at_boot() :: [String.t()]
  def warn_at_boot do
    warnings = boot_warnings()
    Enum.each(warnings, &Logger.warning/1)
    warnings
  end
end
