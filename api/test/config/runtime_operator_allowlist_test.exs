defmodule Barkpark.Config.RuntimeOperatorAllowlistTest do
  # NOT async: mutates process-global env vars and Application env.
  use ExUnit.Case, async: false

  alias BarkparkWeb.Plugs.RequirePlatformOperator

  @runtime_exs Path.join(File.cwd!(), "config/runtime.exs")
  @prod_env %{
    "BARKPARK_RELEASE_CAPTURE_HMAC_SECRET" => String.duplicate("r", 32),
    "DATABASE_URL" => "ecto://postgres:postgres@localhost/ignored",
    "SECRET_KEY_BASE" => String.duplicate("s", 64),
    "PREVIEW_JWT_SECRET" => String.duplicate("p", 32),
    "BARKPARK_CLOAK_KEY" => Base.encode64(String.duplicate("c", 32)),
    "BARKPARK_KEK" => Base.encode64(String.duplicate("k", 32)),
    "PHX_HOST" => "guerrilla.barkpark.cloud"
  }
  @operator_env ~w(BARKPARK_OPERATOR_EMAILS BARKPARK_OPERATOR_TOKEN_IDS BARKPARK_OPERATOR_FAIL_CLOSED)
  @app_keys [:operator_emails, :operator_token_ids, :operator_fail_closed]

  setup do
    keys = Map.keys(@prod_env) ++ @operator_env
    prev = Map.new(keys, fn k -> {k, System.get_env(k)} end)
    prev_app = for k <- @app_keys, do: {k, Application.fetch_env(:barkpark, k)}

    on_exit(fn ->
      Enum.each(prev, fn
        {k, nil} -> System.delete_env(k)
        {k, v} -> System.put_env(k, v)
      end)

      for {k, v} <- prev_app do
        case v do
          {:ok, v} -> Application.put_env(:barkpark, k, v)
          :error -> Application.delete_env(:barkpark, k)
        end
      end
    end)

    Enum.each(@prod_env, fn {k, v} -> System.put_env(k, v) end)
    Enum.each(@operator_env, &System.delete_env/1)
    :ok
  end

  # Evaluate runtime.exs with `env` and apply its operator keys the way a boot
  # would (config.exs defaults first).
  defp boot_with(env) do
    Enum.each(env, fn {k, v} -> System.put_env(k, v) end)
    barkpark = Config.Reader.read!(@runtime_exs, env: :prod)[:barkpark]

    Application.put_env(:barkpark, :operator_emails, Keyword.get(barkpark, :operator_emails, []))

    Application.put_env(
      :barkpark,
      :operator_token_ids,
      Keyword.get(barkpark, :operator_token_ids, [])
    )

    Application.put_env(
      :barkpark,
      :operator_fail_closed,
      Keyword.get(barkpark, :operator_fail_closed, false)
    )
  end

  defp admin_token, do: %Barkpark.Auth.ApiToken{id: Ecto.UUID.generate(), permissions: ["admin"]}

  test "nothing set is UNSET: every admin token passes (unchanged)" do
    boot_with(%{})
    refute RequirePlatformOperator.armed?()
    assert RequirePlatformOperator.permits?(admin_token())
  end

  test "BARKPARK_OPERATOR_EMAILS alone arms the tier with no operator" do
    boot_with(%{"BARKPARK_OPERATOR_EMAILS" => "ops@example.com"})
    assert RequirePlatformOperator.armed?()
    assert RequirePlatformOperator.allowlist() == %{token_ids: []}
    refute RequirePlatformOperator.permits?(admin_token())
  end

  test "BARKPARK_OPERATOR_TOKEN_IDS admits only the listed token" do
    listed = admin_token()

    boot_with(%{
      "BARKPARK_OPERATOR_EMAILS" => "ops@example.com",
      "BARKPARK_OPERATOR_TOKEN_IDS" => " #{listed.id} ,,"
    })

    assert RequirePlatformOperator.permits?(listed)
    refute RequirePlatformOperator.permits?(admin_token())
  end
end
