defmodule Barkpark.Release.RecloakTest.Vault do
  # A private vault, so swapping ciphers here never touches Barkpark.Vault,
  # which async tests use at the same time.
  use Cloak.Vault, otp_app: :barkpark
end

defmodule Barkpark.Release.RecloakTest do
  # NOT async: mutates the process-global env vars config/runtime.exs reads at
  # eval time (same pattern as RuntimeKekPreviousTest).
  use Barkpark.DataCase, async: false

  alias Barkpark.Release.Recloak
  alias Barkpark.Release.RecloakTest.Vault
  alias Barkpark.Repo

  @runtime_exs Path.join(File.cwd!(), "config/runtime.exs")

  @old_key Base.encode64(String.duplicate("o", 32))
  @new_key Base.encode64(String.duplicate("n", 32))

  @prod_env %{
    "BARKPARK_RELEASE_CAPTURE_HMAC_SECRET" => String.duplicate("r", 32),
    "DATABASE_URL" => "ecto://postgres:postgres@localhost/ignored",
    "SECRET_KEY_BASE" => String.duplicate("s", 64),
    "PREVIEW_JWT_SECRET" => String.duplicate("p", 32),
    "BARKPARK_KEK" => Base.encode64(String.duplicate("k", 32)),
    "PHX_HOST" => "recloak.example.test"
  }

  @cloak_env ~w(BARKPARK_CLOAK_KEY BARKPARK_CLOAK_KEY_PREVIOUS BARKPARK_CLOAK_KEY_VERSION)

  setup do
    keys = Map.keys(@prod_env) ++ @cloak_env
    prev = Map.new(keys, fn k -> {k, System.get_env(k)} end)

    on_exit(fn ->
      Enum.each(prev, fn
        {k, nil} -> System.delete_env(k)
        {k, v} -> System.put_env(k, v)
      end)
    end)

    Enum.each(@prod_env, fn {k, v} -> System.put_env(k, v) end)
    :ok
  end

  # The Barkpark.Vault ciphers config/runtime.exs builds from these env vars.
  defp ciphers(env) do
    Enum.each(@cloak_env, &System.delete_env/1)
    Enum.each(env, fn {k, v} -> System.put_env(k, v) end)

    Config.Reader.read!(@runtime_exs, env: :prod)
    |> get_in([:barkpark, Barkpark.Vault, :ciphers])
  end

  defp before_rotation, do: ciphers(%{"BARKPARK_CLOAK_KEY" => @old_key})

  defp during_rotation do
    ciphers(%{
      "BARKPARK_CLOAK_KEY" => @new_key,
      "BARKPARK_CLOAK_KEY_PREVIOUS" => @old_key,
      "BARKPARK_CLOAK_KEY_VERSION" => "2"
    })
  end

  defp after_rotation do
    ciphers(%{"BARKPARK_CLOAK_KEY" => @new_key, "BARKPARK_CLOAK_KEY_VERSION" => "2"})
  end

  defp use_vault(ciphers) do
    if Process.whereis(Vault), do: stop_supervised!(Vault)
    start_supervised!({Vault, ciphers: ciphers})
  end

  defp now, do: NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

  # One row per listed column, its Cloak value sealed by the running vault.
  # Returns %{{table, column} => {primary key, plaintext}}.
  defp seal_one_row_per_field! do
    {:ok, org} = Barkpark.Tenancy.create_organization(%{slug: "recloak-org", name: "Recloak"})

    {:ok, token} =
      Barkpark.Auth.create_token(
        "recloak-test-bearer-#{System.unique_integer([:positive])}",
        "recloak",
        "production",
        ["read"]
      )

    ts = %{inserted_at: now(), updated_at: now()}
    later = NaiveDateTime.add(now(), 600)
    seal = &Vault.encrypt!/1

    rows = [
      {"users", :totp_secret, "TOTPSECRETBASE32",
       &Map.merge(ts, %{email: "recloak@example.test", hashed_password: "x", totp_secret: &1})},
      {"oidc_connections", :client_secret, "oidc-client-secret",
       &Map.merge(ts, %{
         organization_id: Ecto.UUID.dump!(org.id),
         issuer: "https://idp.example.test",
         client_id: "recloak-client",
         client_secret: &1
       })},
      {"social_providers", :client_secret, "social-client-secret",
       &Map.merge(ts, %{provider: "recloak-test", client_id: "recloak-client", client_secret: &1})},
      {"plugin_settings", :settings, Jason.encode!(%{"api_key" => "plugin-secret"}),
       &%{plugin_name: "recloak_test", updated_at: now(), settings: &1}},
      {"secrets", :value, "instance-wide-secret",
       &%{name: "RECLOAK_TEST", updated_at: now(), value: &1}},
      {"login_tickets", :api_token, "login-ticket-bearer",
       &Map.merge(ts, %{ticket_hash: "recloak-ticket", expires_at: later, api_token: &1})},
      {"token_sessions", :raw_token, "token-session-bearer",
       &Map.merge(ts, %{
         api_token_id: Ecto.UUID.dump!(token.id),
         session_hash: "recloak-session",
         raw_token: &1
       })},
      {"sso_flows", :code_verifier, "pkce-code-verifier",
       &%{
         inserted_at: now(),
         state_hash: "recloak-state",
         provider: "recloak",
         expires_at: later,
         code_verifier: &1
       }}
    ]

    assert Enum.map(rows, fn {t, c, _, _} -> {t, c} end) == Recloak.fields()

    Map.new(rows, fn {table, column, plaintext, build} ->
      row = build.(seal.(plaintext))

      {pk, row} =
        if table == "plugin_settings",
          do: {row.plugin_name, row},
          else:
            (
              id = Ecto.UUID.bingenerate()
              {id, Map.put(row, :id, id)}
            )

      {1, _} = Repo.insert_all(table, [row])
      {{table, column}, {pk, plaintext}}
    end)
  end

  defp stored(table, column, pk) do
    pk_field = if table == "plugin_settings", do: :plugin_name, else: :id

    Repo.one!(from(r in table, where: field(r, ^pk_field) == ^pk, select: field(r, ^column)))
  end

  defp loads(sealed) do
    Map.new(sealed, fn {{table, column} = key, {pk, _plaintext}} ->
      # A wrong key under a matching tag decrypts to `{:ok, :error}`.
      case Vault.decrypt(stored(table, column, pk)) do
        {:ok, plaintext} when is_binary(plaintext) -> {key, {:ok, plaintext}}
        _ -> {key, :error}
      end
    end)
  end

  defp expected(sealed),
    do: Map.new(sealed, fn {key, {_pk, plaintext}} -> {key, {:ok, plaintext}} end)

  test "while the previous key is set, every Cloak field still loads before the re-encrypt" do
    use_vault(before_rotation())
    sealed = seal_one_row_per_field!()

    use_vault(during_rotation())
    assert loads(sealed) == expected(sealed)

    assert Jason.decode!(Vault.decrypt!(stored("plugin_settings", :settings, "recloak_test"))) ==
             %{"api_key" => "plugin-secret"}
  end

  test "control: without the previous key, the old rows do not load" do
    use_vault(before_rotation())
    sealed = seal_one_row_per_field!()

    use_vault(after_rotation())
    assert Enum.all?(loads(sealed), fn {_key, result} -> result == :error end)
  end

  test "after recloak/0 and with the previous key removed, every listed field loads under the new key" do
    use_vault(before_rotation())
    sealed = seal_one_row_per_field!()

    use_vault(during_rotation())

    capture =
      ExUnit.CaptureIO.capture_io(fn ->
        send(self(), {:result, Barkpark.Release.recloak(boot: fn -> :ok end, vault: Vault)})
      end)

    assert_received {:result, {:ok, counts}}
    assert capture =~ "cloak re-encrypt: {:ok,"

    for {table, column} <- Recloak.fields() do
      assert %{recloaked: 1, failed: 0, changed: 0} = counts["#{table}.#{column}"]
    end

    use_vault(after_rotation())
    assert loads(sealed) == expected(sealed)

    # Running it again finds nothing left to do.
    assert {:ok, again} = Recloak.run(vault: Vault)
    assert Enum.all?(again, fn {_f, c} -> c.recloaked == 0 and c.failed == 0 end)
  end

  test "a scoped secret is FieldCipher, not Cloak, and is left alone" do
    use_vault(during_rotation())
    ws = Barkpark.TenancyFixtures.create_workspace!()
    id = Ecto.UUID.bingenerate()
    envelope = Jason.encode!(%{"not" => "cloak"})

    {1, _} =
      Repo.insert_all("secrets", [
        %{
          id: id,
          name: "SCOPED",
          value: envelope,
          workspace_id: Ecto.UUID.dump!(ws.id),
          updated_at: now()
        }
      ])

    assert {:ok, counts} = Recloak.run(vault: Vault)
    assert counts["secrets.value"].failed == 0
    assert stored("secrets", :value, id) == envelope
  end

  test "a row no cipher opens is reported and left as it was" do
    use_vault(during_rotation())
    other = ciphers(%{"BARKPARK_CLOAK_KEY" => Base.encode64(String.duplicate("x", 32))})
    use_vault(other)
    sealed = Vault.encrypt!("unknown-key")
    use_vault(during_rotation())

    {1, _} =
      Repo.insert_all("plugin_settings", [
        %{plugin_name: "recloak_lost", updated_at: now(), settings: sealed}
      ])

    assert {:error, counts} = Recloak.run(vault: Vault)
    assert counts["plugin_settings.settings"].failed == 1
    assert stored("plugin_settings", :settings, "recloak_lost") == sealed
  end

  test "every schema field typed as a Cloak field is listed" do
    {:ok, modules} = :application.get_key(:barkpark, :modules)

    cloak_fields =
      for mod <- modules,
          Code.ensure_loaded?(mod),
          function_exported?(mod, :__schema__, 1),
          source = mod.__schema__(:source),
          is_binary(source),
          field <- mod.__schema__(:fields),
          mod.__schema__(:type, field) in [Barkpark.EncryptedBinary, Barkpark.EncryptedMap],
          uniq: true,
          do: {source, field}

    assert cloak_fields != []
    assert cloak_fields -- Recloak.fields() == []
  end

  describe "runtime.exs" do
    test "an unset version and no previous key keep the single V1 cipher" do
      assert [default: {Cloak.Ciphers.AES.GCM, opts}] = before_rotation()
      assert opts[:tag] == "AES.GCM.V1"
    end

    test "the previous key becomes a retired cipher one version below" do
      assert [default: {_, new}, retired: {_, old}] = during_rotation()
      assert new[:tag] == "AES.GCM.V2"
      assert old[:tag] == "AES.GCM.V1"
      assert old[:key] == :crypto.hash(:sha256, @old_key)
    end

    test "a previous key without a raised version refuses to boot" do
      assert_raise RuntimeError, ~r/BARKPARK_CLOAK_KEY_VERSION is 1/, fn ->
        ciphers(%{"BARKPARK_CLOAK_KEY" => @new_key, "BARKPARK_CLOAK_KEY_PREVIOUS" => @old_key})
      end
    end

    test "a version that is not a whole number of 1 or more refuses to boot" do
      for bad <- ["0", "two", "2.5", ""] do
        assert_raise RuntimeError, ~r/BARKPARK_CLOAK_KEY_VERSION must be/, fn ->
          ciphers(%{"BARKPARK_CLOAK_KEY" => @new_key, "BARKPARK_CLOAK_KEY_VERSION" => bad})
        end
      end
    end

    test "a blank previous key is the same as none" do
      assert [default: _] =
               ciphers(%{"BARKPARK_CLOAK_KEY" => @new_key, "BARKPARK_CLOAK_KEY_PREVIOUS" => " "})
    end
  end
end
