defmodule Barkpark.Auth.AppPairings do
  @moduledoc """
  Pair a phone app with a code its user approves in Studio.

      app                         instance                       Studio (signed in)
      ── POST /v1/auth/app-pairings {device_name, secret} ──►
      ◄── {pairing_id, code "ABCD-EFGH", expires_at} ──────
      shows the code                                    user types the code,
                                                        sees the device name,
                                                        passes step-up, approves
      ── POST …/app-pairings/:id/collect {secret} ──►    (`approve/5`)
      ◄── 202 pending … then 201 {token} once ─────────

  The token is minted at the collect that follows an approval, inside the same
  transaction that marks the pairing `collected`, so a minted token exists only
  once it is on its way to the app, and no token is ever stored here. Its owner
  and its minter are both the approving user, so it is `self_minted`
  (`Barkpark.Auth.SelfMinted.base/1`). Nobody can approve for another user:
  there is no field naming one, the owner is the signed-in approver.

  ## Security

    * The code and the poll secret are stored only as SHA-256 hashes, and a
      row found by its hash is compared again with `Plug.Crypto.secure_compare/2`.
    * Single use: approval and collection are each one conditional UPDATE on
      the status, so two racing calls cannot both win.
    * Expiry: ten minutes from start, for the whole flow.
    * Attempt limits: `@max_failed_attempts` wrong passwords or wrong poll
      secrets against one pairing lock it. Per IP and per user the buckets in
      `allow?/3` meter starts, lookups and collects; a wrong code costs a
      lookup. At most `@max_pending` codes are live at once, which bounds the
      odds of a guessed code.
    * Step-up (`step_up/4`) is the personal-token mint's: a session that
      presented an MFA factor within the step-up window, or the current
      password through `Accounts.reauthenticate/2` and its shared per-user
      budget.
    * Audit: `app_pairing_approved` at approval and `app_token_minted` at
      collection. Neither carries the code, the secret, the token or the
      device name.
  """

  import Ecto.Query, only: [from: 2]

  alias Barkpark.{Accounts, Audit, Auth, RateLimiter, Repo}
  alias Barkpark.Accounts.{User, UserSession}
  alias Barkpark.Auth.AppPairing
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  # No 0/O, 1/I/L: a code is read off a phone and typed by hand.
  @code_alphabet ~c"ABCDEFGHJKMNPQRSTUVWXYZ23456789"
  @code_length 8
  @ttl_seconds 600
  @max_failed_attempts 5
  @max_pending 1_000
  @poll_interval_seconds 3
  @device_name_max 64
  @secret_min_bytes 32
  @secret_max_bytes 512
  @app_token_permissions ~w(read write chat)
  @app_token_prefix "bpapp_"
  @seat_roles ~w(owner admin member)

  # {capacity, refill per second}
  @limits %{
    start: {5, 5 / 600},
    collect: {120, 2},
    lookup_ip: {20, 20 / 600},
    lookup_user: {10, 10 / 600}
  }

  @type step_up :: :mfa | :password

  @doc "Seconds a pairing lives, from start to the last moment it can be collected."
  def ttl_seconds, do: @ttl_seconds

  @doc "Wrong passwords or poll secrets one pairing takes before it is locked."
  def max_failed_attempts, do: @max_failed_attempts

  @doc "Seconds the app should wait between collects."
  def poll_interval_seconds, do: @poll_interval_seconds

  @doc "The permissions a paired token carries: the app-token set."
  def app_token_permissions, do: @app_token_permissions

  @doc """
  `:ok` when `kind` (`:start`, `:collect`, `:lookup_ip`, `:lookup_user`) has
  budget left for `subject` (an IP or a user id); `source` is the conn or
  connect info `RateLimiter.scoped_key/2` reads its test scope from.
  """
  @spec allow?(atom(), term(), String.t()) :: boolean()
  def allow?(kind, source, subject) when is_map_key(@limits, kind) do
    {capacity, refill} = Map.fetch!(@limits, kind)

    RateLimiter.check(RateLimiter.scoped_key(source, {:app_pairing, kind, subject}),
      capacity: capacity,
      refill_per_sec: refill
    ) == :ok
  end

  @doc """
  Start a pairing for the device named `device_name`, polled with `secret` (at
  least #{@secret_min_bytes} bytes the app generated and keeps). Returns the
  row and the code in its display form, `"ABCD-EFGH"`.
  """
  @spec start(term(), term()) ::
          {:ok, %{pairing: AppPairing.t(), code: String.t()}}
          | {:error, :invalid_device_name | :invalid_secret | :busy}
  def start(device_name, secret) do
    now = now()

    with {:ok, name} <- clean_device_name(device_name),
         :ok <- valid_secret(secret),
         :ok <- sweep(now),
         :ok <- below_pending_cap(now) do
      insert_pending(name, secret, now, 3)
    end
  end

  defp insert_pending(name, secret, now, tries) do
    code = generate_code()

    row = %AppPairing{
      code_hash: hash(code),
      secret_hash: hash(secret),
      device_name: name,
      status: "pending",
      expires_at: DateTime.add(now, @ttl_seconds, :second)
    }

    try do
      {:ok, %{pairing: Repo.insert!(row), code: display_code(code)}}
    rescue
      # A code that collides with a live or recent row: draw another.
      e in Ecto.ConstraintError ->
        if tries > 1,
          do: insert_pending(name, secret, now, tries - 1),
          else: reraise(e, __STACKTRACE__)
    end
  end

  @doc "A pending, unexpired, unlocked pairing for the typed `code`."
  @spec find_pending(term()) :: {:ok, AppPairing.t()} | {:error, :not_found}
  def find_pending(code) do
    with {:ok, normalized} <- normalize_code(code),
         digest = hash(normalized),
         %AppPairing{} = row <- Repo.one(live_query("pending", digest)),
         true <- Plug.Crypto.secure_compare(digest, row.code_hash) do
      {:ok, row}
    else
      _ -> {:error, :not_found}
    end
  end

  defp live_query(status, digest) do
    now = now()

    from(p in AppPairing,
      where:
        p.code_hash == ^digest and p.status == ^status and p.expires_at > ^now and
          p.failed_attempts < ^@max_failed_attempts
    )
  end

  @doc """
  Approve pairing `id` for `user` into `workspace_id`. `session` is the
  approver's own live login session (`Accounts.verify_user_session/1`, re-run
  by the caller at submit) and `password` the step-up when that session is not
  MFA-fresh. The approver needs an owner, admin or member seat in the
  workspace.

  A wrong password counts against the pairing; the last allowed one locks it.
  """
  @spec approve(binary(), User.t(), UserSession.t(), term(), binary()) ::
          {:ok, AppPairing.t()}
          | {:error,
             :not_found
             | :step_up_required
             | :invalid_password
             | :reauth_rate_limited
             | :no_seat
             | term()}
  def approve(id, %User{id: uid} = user, %UserSession{user_id: uid} = session, password, ws_id)
      when is_binary(id) do
    with {:ok, method} <- step_up(user, session, password, id),
         :ok <- seated(uid, ws_id) do
      Repo.transaction(fn ->
        with {:ok, row} <- claim(id, "pending", "approved", approved_set(uid, ws_id)),
             {:ok, _event} <- audit_approval(row, uid, ws_id, method) do
          row
        else
          {:error, reason} -> Repo.rollback(reason)
        end
      end)
    end
  end

  def approve(_id, _user, _session, _password, _ws_id), do: {:error, :not_found}

  @doc """
  The personal-token mint's step-up: `{:ok, :mfa}` for a session that presented
  an MFA factor within the step-up window, else `{:ok, :password}` when
  `password` is the user's current one. A wrong password counts against
  pairing `id`. No password at all is `:step_up_required` and costs nothing.
  """
  @spec step_up(User.t(), UserSession.t(), term(), binary()) ::
          {:ok, step_up()}
          | {:error, :step_up_required | :invalid_password | :reauth_rate_limited}
  def step_up(%User{} = user, %UserSession{} = session, password, id) do
    cond do
      UserSession.mfa_fresh?(session) ->
        {:ok, :mfa}

      not is_binary(password) or password == "" ->
        {:error, :step_up_required}

      true ->
        case Accounts.reauthenticate(user, password) do
          :ok ->
            {:ok, :password}

          {:error, :invalid_password} ->
            fail_attempt(id)
            {:error, :invalid_password}

          {:error, :reauth_rate_limited} = limited ->
            limited
        end
    end
  end

  defp approved_set(uid, ws_id) do
    [approved_by_user_id: uid, approved_workspace_id: ws_id, approved_at: now()]
  end

  @doc """
  The app's poll. With the right `secret`: `:pending` until approved, then
  `{:ok, %{token: raw, api_token: row}}` exactly once, then `{:error, :gone}`.
  An expired or locked pairing is `:gone` too. A wrong secret or unknown id is
  `:not_found`, and a wrong secret counts against the pairing.
  """
  @spec collect(term(), term()) ::
          :pending
          | {:ok, %{token: String.t(), api_token: Auth.ApiToken.t()}}
          | {:error, :not_found | :gone | :no_seat | term()}
  def collect(id, secret) do
    with {:ok, uuid} <- Ecto.UUID.cast(id),
         true <- is_binary(secret),
         %AppPairing{} = row <- Repo.get(AppPairing, uuid),
         :ok <- match_secret(row, secret) do
      cond do
        dead?(row) -> {:error, :gone}
        row.status == "pending" -> :pending
        true -> deliver(row)
      end
    else
      _ -> {:error, :not_found}
    end
  end

  defp match_secret(row, secret) do
    if Plug.Crypto.secure_compare(hash(secret), row.secret_hash) do
      :ok
    else
      fail_attempt(row.id)
      :error
    end
  end

  defp dead?(row) do
    row.status in ["collected", "locked"] or row.failed_attempts >= @max_failed_attempts or
      DateTime.compare(row.expires_at, now()) != :gt
  end

  # Claim, re-check the seat, mint, record: one transaction, so a refused or
  # failed mint leaves the pairing `approved` and nothing minted.
  defp deliver(%AppPairing{id: id}) do
    Repo.transaction(fn ->
      with {:ok, row} <- claim(id, "approved", "collected", collected_at: now()),
           %User{} = user <- Repo.get(User, row.approved_by_user_id),
           :ok <- seated(user.id, row.approved_workspace_id),
           {:ok, raw, token} <- mint(user, row.approved_workspace_id),
           {1, _} <- set_token(id, token.id),
           {:ok, _event} <- audit_mint(token, user, row) do
        %{token: raw, api_token: token}
      else
        {:error, reason} -> Repo.rollback(reason)
        _ -> Repo.rollback(:gone)
      end
    end)
  end

  # Owner and minter are the approver: the row comes out `self_minted`.
  defp mint(%User{} = user, ws_id) do
    raw = @app_token_prefix <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

    case Auth.create_token(raw, "app:" <> user.email, "production", @app_token_permissions, ws_id,
           class: :app,
           owner_user_id: user.id,
           minted_by_user_id: user.id
         ) do
      {:ok, token} -> {:ok, raw, token}
      {:error, _} -> {:error, :mint_failed}
    end
  end

  defp set_token(id, token_id) do
    from(p in AppPairing, where: p.id == ^id)
    |> Repo.update_all(set: [api_token_id: token_id, updated_at: now()])
  end

  # One conditional UPDATE: only a live row in `from` moves, so two racing
  # approvals or collects cannot both win.
  defp claim(id, from, to, set) do
    now = now()

    query =
      from(p in AppPairing,
        where:
          p.id == ^id and p.status == ^from and p.expires_at > ^now and
            p.failed_attempts < ^@max_failed_attempts,
        select: p
      )

    case Repo.update_all(query, set: [status: to, updated_at: now] ++ set) do
      {1, [row]} -> {:ok, row}
      _ -> {:error, if(from == "pending", do: :not_found, else: :gone)}
    end
  end

  defp fail_attempt(id) do
    from(p in AppPairing, where: p.id == ^id and p.status in ["pending", "approved"])
    |> Repo.update_all(inc: [failed_attempts: 1], set: [updated_at: now()])

    from(p in AppPairing,
      where:
        p.id == ^id and p.failed_attempts >= ^@max_failed_attempts and p.status != "collected"
    )
    |> Repo.update_all(set: [status: "locked"])

    :ok
  end

  defp seated(uid, ws_id) do
    with {:ok, ws} <- Ecto.UUID.cast(ws_id),
         role when role in @seat_roles <- TenancyAuth.membership_role(uid, ws, :user) do
      :ok
    else
      _ -> {:error, :no_seat}
    end
  end

  defp audit_approval(row, uid, ws_id, method) do
    Audit.emit(%{
      category: "token",
      action: "app_pairing_approved",
      subject: row.id,
      actor_type: "user",
      actor_id: uid,
      workspace_id: ws_id,
      metadata: %{"pairing_id" => row.id, "step_up" => Atom.to_string(method)}
    })
  end

  # The same event the Cloud-proxied mint writes, naming the pairing. No email:
  # the label `app:<email>` is recorded as `app:<user id>` (owner ruling #32).
  defp audit_mint(token, user, row) do
    Audit.emit(%{
      category: "token",
      action: "app_token_minted",
      subject: token.id,
      actor_type: "user",
      actor_id: user.id,
      workspace_id: row.approved_workspace_id,
      metadata: %{
        "user_id" => user.id,
        "label" => "app:" <> user.id,
        "permissions" => token.permissions,
        "seat" => "existing",
        "pairing_id" => row.id
      }
    })
  end

  defp sweep(now) do
    cutoff = DateTime.add(now, -@ttl_seconds, :second)
    from(p in AppPairing, where: p.expires_at < ^cutoff) |> Repo.delete_all()
    :ok
  end

  defp below_pending_cap(now) do
    live =
      from(p in AppPairing, where: p.status == "pending" and p.expires_at > ^now)
      |> Repo.aggregate(:count)

    if live < @max_pending, do: :ok, else: {:error, :busy}
  end

  @doc "A cleaned device name: trimmed, control characters dropped, at most #{@device_name_max} characters."
  @spec clean_device_name(term()) :: {:ok, String.t()} | {:error, :invalid_device_name}
  def clean_device_name(name) when is_binary(name) do
    cleaned =
      if String.valid?(name),
        do:
          name
          |> String.replace(~r/[\p{C}]+/u, " ")
          |> String.trim()
          |> String.slice(0, @device_name_max),
        else: ""

    if cleaned == "", do: {:error, :invalid_device_name}, else: {:ok, cleaned}
  end

  def clean_device_name(_name), do: {:error, :invalid_device_name}

  defp valid_secret(secret)
       when is_binary(secret) and byte_size(secret) >= @secret_min_bytes and
              byte_size(secret) <= @secret_max_bytes,
       do: :ok

  defp valid_secret(_secret), do: {:error, :invalid_secret}

  @doc "The typed code in its stored form: upper case, separators and spaces dropped."
  @spec normalize_code(term()) :: {:ok, String.t()} | :error
  def normalize_code(code) when is_binary(code) do
    normalized = if String.valid?(code), do: code, else: ""

    normalized =
      normalized |> String.upcase() |> String.replace(~r/[\s\-]/u, "")

    if byte_size(normalized) == @code_length and
         Enum.all?(String.to_charlist(normalized), &(&1 in @code_alphabet)),
       do: {:ok, normalized},
       else: :error
  end

  def normalize_code(_code), do: :error

  @doc "A stored-form code as it is shown: `ABCD-EFGH`."
  @spec display_code(String.t()) :: String.t()
  def display_code(<<a::binary-size(4), b::binary-size(4)>>), do: a <> "-" <> b

  # Rejection sampling over strong random bytes: 248 is the largest multiple of
  # 31 below 256, so every letter is equally likely.
  defp generate_code(acc \\ []) do
    if length(acc) == @code_length do
      List.to_string(acc)
    else
      <<byte>> = :crypto.strong_rand_bytes(1)

      if byte < 248,
        do: generate_code([Enum.at(@code_alphabet, rem(byte, 31)) | acc]),
        else: generate_code(acc)
    end
  end

  defp hash(value), do: :crypto.hash(:sha256, value) |> Base.encode16(case: :lower)

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:microsecond)
end
