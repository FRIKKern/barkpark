defmodule Barkpark.Content.ProofVerifierTest do
  use ExUnit.Case, async: false

  alias Barkpark.Content.{ProofJCS, ProofVerifier, ReleaseProofUse}
  alias Barkpark.Repo
  alias Ecto.Adapters.SQL.Sandbox

  @now 1_800_000_000
  @identity %{
    "repository_id" => "123",
    "repository_owner_id" => "456",
    "job_workflow_sha" => String.duplicate("a", 40),
    "job_workflow_ref" => "judge/release/.github/workflows/proof.yml@refs/heads/main",
    "environment" => "production"
  }
  @pins %{
    "project_id" => "project-1",
    "dataset" => "production",
    "key_id" => "judge-1",
    "code_hash" => "code-v1",
    "env_hash" => "env-v1"
  }
  @ref %{
    "document_id" => "about",
    "revision" => "r1",
    "judge_version" => "v1",
    "content_hash" => "sha1"
  }
  @current %{
    "project_id" => "project-1",
    "dataset" => "production",
    "release_id" => "release-2",
    "expected_active_pointer" => "release-1",
    "manifest" => [@ref]
  }

  setup_all do
    rsa = JOSE.JWK.generate_key({:rsa, 2048})
    {_, jwk} = rsa |> JOSE.JWK.to_public() |> JOSE.JWK.to_map()
    {public, private} = :crypto.generate_key(:eddsa, :ed25519)

    config = %{
      now: @now,
      receipt_secret: :crypto.strong_rand_bytes(32),
      audience: "barkpark-release",
      oidc_keys: %{"actions" => jwk},
      keys: %{"judge-1" => public},
      revoked_keys: [],
      trust: [Map.merge(@identity, @pins)]
    }

    original = Application.fetch_env(:barkpark, ProofVerifier)

    on_exit(fn ->
      case original do
        {:ok, old} -> configure(old)
        :error -> Application.delete_env(:barkpark, ProofVerifier)
      end
    end)

    %{rsa: rsa, private: private, config: config}
  end

  setup %{config: config} = context do
    configure(config)
    id = Ecto.UUID.generate()
    jwt = token(context)
    bundle = bundle(id, jwt)
    %{id: id, jwt: jwt, bundle: bundle}
  end

  test "RFC 8785 escaping, nested UTF-16 key order, number boundaries and array order" do
    value = %{
      "z" => [%{"\uE000" => "\n\u001f\\\"/", "😀" => [true, false, nil]}],
      "a" => [333_333_333.33333329, 1.0e30, 4.50, 2.0e-3, 1.0e-27, -0.0, 1.0e-6, 1.0e20, 1.0e21]
    }

    assert ProofJCS.encode(value) ==
             {:ok,
              ~S|{"a":[333333333.3333333,1e+30,4.5,0.002,1e-27,0,0.000001,100000000000000000000,1e+21],"z":[{"😀":[true,false,null],"":"\n\u001f\\\"/"}]}|}

    for term <- [%{key: "value"}, <<255>>, 9_007_199_254_740_993] do
      assert {:error, :invalid_json} = ProofJCS.encode(term)
    end
  end

  test "rejects a builder's owner or repository even with a valid GitHub signature", c do
    for field <- ~w(repository_owner_id repository_id) do
      assert {:error, :untrusted_proof} = approve_token(c, token(c, %{field => "999"}))
    end
  end

  test "pins the workflow, environment and hashes as a single trust rule", c do
    for field <- ~w(job_workflow_ref job_workflow_sha environment) do
      assert {:error, :untrusted_proof} = approve_token(c, token(c, %{field => "other"}))
    end

    for field <- ~w(code_hash env_hash) do
      assert {:error, :untrusted_proof} = approve(c, Map.put(c.bundle, field, "other"))
    end

    [rule] = c.config.trust

    configure(%{
      c.config
      | trust: [%{rule | "environment" => "dev"}, %{rule | "code_hash" => "other"}]
    })

    assert {:error, :untrusted_proof} = approve(c)
  end

  test "requires an authentic, current, issuer- and audience-bound JWT for this bundle", c do
    for changes <- [
          %{"aud" => "other"},
          %{"iss" => "other"},
          %{"exp" => @now},
          %{"nbf" => @now + 90},
          %{"iat" => @now + 90},
          %{"environment" => nil}
        ] do
      assert {:error, :invalid_oidc} = approve_token(c, token(c, changes))
    end

    [h, p, _] = String.split(c.jwt, ".")

    for jwt <- ["invalid", h <> "." <> p <> ".AA", h <> "." <> p <> "."] do
      assert {:error, :invalid_oidc} = approve_token(c, jwt)
    end

    other = token(c, %{"jti" => "a different valid JWT"})
    assert {:error, :invalid_oidc} = ProofVerifier.approve(c.bundle, sign(c, c.bundle), other)
  end

  test "rejects an unsigned OIDC token with alg none", c do
    [_, payload, _] = String.split(c.jwt, ".")
    header = Base.url_encode64(~s({"alg":"none","kid":"actions"}), padding: false)
    assert {:error, :invalid_oidc} = approve_token(c, "#{header}.#{payload}.")
  end

  test "rejects an HS256 OIDC token with the registered key ID", c do
    key = JOSE.JWK.generate_key({:oct, 32})
    header = %{"alg" => "HS256", "kid" => "actions"}
    {_, jwt} = JOSE.JWT.sign(key, header, JOSE.JWT.peek_payload(c.jwt)) |> JOSE.JWS.compact()
    assert {:error, :invalid_oidc} = approve_token(c, jwt)
  end

  test "requires a signature and binds every measurement and release field", c do
    signature = sign(c, c.bundle)
    assert {:error, :invalid_signature} = ProofVerifier.approve(c.bundle, nil, c.jwt)

    for field <-
          ~w(laws boxes outline reading_order contrast stress diffs release_id project_id dataset
                     expected_active_pointer proof_id code_hash env_hash) do
      changed = Map.put(c.bundle, field, "different")
      assert {:error, :invalid_signature} = ProofVerifier.approve(changed, signature, c.jwt)
    end

    for field <-
          ~w(status laws boxes outline reading_order contrast stress diffs expected_active_pointer) do
      assert {:error, :invalid_bundle} = approve(c, Map.delete(c.bundle, field))
    end

    assert {:error, :invalid_bundle} = approve(c, %{c.bundle | "status" => "fail"})

    assert {:error, :invalid_signature} =
             ProofVerifier.approve(%{c.bundle | "expires_at" => 1}, signature, c.jwt)
  end

  test "rejects a proof signed by a different Ed25519 key under the active judge ID", c do
    {_, other_private} = :crypto.generate_key(:eddsa, :ed25519)
    assert {:ok, _} = approve(c)
    assert {:error, :invalid_signature} = approve(%{c | private: other_private})
  end

  test "rejects expired proofs and unknown or revoked judge keys", c do
    assert {:error, :expired_proof} = approve(c, %{c.bundle | "expires_at" => @now})
    assert {:error, :unknown_key} = approve(c, %{c.bundle | "key_id" => "unknown"})
    configure(%{c.config | revoked_keys: ["judge-1"]})
    assert {:error, :revoked_key} = approve(c)
  end

  test "activation checks the stored approval, key and trust again after acquiring locks", c do
    :ok = Sandbox.checkout(Repo)
    assert {:ok, receipt} = approve(c)
    assert {:error, :invalid_receipt} = activate(receipt <> "x")

    for {config, error} <- [
          {%{c.config | keys: %{}}, :unknown_key},
          {%{c.config | revoked_keys: ["judge-1"]}, :revoked_key},
          {%{c.config | trust: []}, :untrusted_proof}
        ] do
      configure(c.config)

      lock = fn ->
        assert Repo.in_transaction?()
        configure(config)
        {:ok, @current}
      end

      assert {:error, ^error} =
               ProofVerifier.activate(receipt, lock, fn _ -> flunk("published") end)
    end

    refute Repo.get(ReleaseProofUse, c.id)
  end

  test "compares every live reference, release scope, pointer and manifest membership", c do
    :ok = Sandbox.checkout(Repo)
    assert {:ok, receipt} = approve(c)

    for field <- Map.keys(@ref) do
      current = %{@current | "manifest" => [Map.put(@ref, field, "different")]}
      assert {:error, :release_mismatch} = activate(receipt, current)
    end

    for field <- ~w(project_id dataset release_id expected_active_pointer) do
      assert {:error, :release_mismatch} =
               activate(receipt, Map.put(@current, field, "different"))
    end

    assert {:error, :release_mismatch} = activate(receipt, %{@current | "manifest" => []})
    refute Repo.get(ReleaseProofUse, c.id)
  end

  test "scheduled activation accepts a sealed approval after OIDC key rotation exactly once", c do
    :ok = Sandbox.checkout(Repo)
    assert {:ok, receipt} = approve(c)
    configure(%{c.config | oidc_keys: %{}})
    assert {:error, :invalid_oidc} = approve(c)
    assert {:ok, "release-2"} = activate(receipt)

    assert %ReleaseProofUse{
             receipt: ^receipt,
             project_id: "project-1",
             dataset: "production",
             release_id: "release-2"
           } = Repo.get!(ReleaseProofUse, c.id)

    assert {:error, :proof_replayed} = activate(receipt)
    assert Repo.get!(ReleaseProofUse, c.id).receipt == receipt
  end

  test "the JWT must be live at approval, but only the proof must remain live at activation", c do
    :ok = Sandbox.checkout(Repo)
    deadline = @now + 1
    jwt = token(c, %{"exp" => deadline})
    assert {:ok, scheduled} = approve_token(c, jwt)
    assert {:ok, short} = approve(c, %{c.bundle | "expires_at" => deadline})

    configure(%{c.config | now: deadline})
    assert {:error, :invalid_oidc} = approve_token(c, jwt)
    assert {:error, :expired_proof} = activate(short)
    assert {:ok, "release-2"} = activate(scheduled)
  end

  test "a failed pointer update rolls back the spend", c do
    :ok = Sandbox.checkout(Repo)
    assert {:ok, receipt} = approve(c)

    assert {:error, :conflict} =
             ProofVerifier.activate(receipt, fn -> {:ok, @current} end, fn _ ->
               assert Repo.get(ReleaseProofUse, c.id)
               {:error, :conflict}
             end)

    refute Repo.get(ReleaseProofUse, c.id)
    assert {:ok, "release-2"} = activate(receipt)
  end

  test "two independent transactions racing on a proof ID have one winner", c do
    assert {:ok, receipt} = approve(c)

    on_exit(fn ->
      Barkpark.Unboxed.run(Repo, fn ->
        if row = Repo.get(ReleaseProofUse, c.id), do: Repo.delete!(row)
      end)
    end)

    parent = self()

    tasks =
      for _ <- 1..2 do
        Task.async(fn ->
          Barkpark.Unboxed.run(Repo, fn ->
            ProofVerifier.activate(
              receipt,
              fn ->
                send(parent, {:ready, self()})
                assert_receive :go, 5000
                {:ok, @current}
              end,
              &publish/1
            )
          end)
        end)
      end

    for _ <- tasks, do: assert_receive({:ready, _}, 5000)
    for task <- tasks, do: send(task.pid, :go)
    assert Enum.sort(Task.await_many(tasks)) == [{:error, :proof_replayed}, {:ok, "release-2"}]
  end

  defp configure(config), do: Application.put_env(:barkpark, ProofVerifier, config)

  defp token(c, changes \\ %{}) do
    claims =
      @identity
      |> Map.merge(%{
        "aud" => c.config.audience,
        "iss" => "https://token.actions.githubusercontent.com",
        "iat" => @now,
        "nbf" => @now - 1,
        "exp" => @now + 300
      })
      |> Map.merge(changes)

    {_, compact} =
      JOSE.JWT.sign(c.rsa, %{"alg" => "RS256", "kid" => "actions"}, claims)
      |> JOSE.JWS.compact()

    compact
  end

  defp bundle(id, jwt) do
    @current
    |> Map.merge(@pins)
    |> Map.merge(%{
      "proof_id" => id,
      "expires_at" => @now + 3600,
      "oidc_sha256" => Base.encode16(:crypto.hash(:sha256, jwt), case: :lower),
      "status" => "pass",
      "laws" => ["legibility"],
      "boxes" => [1.5, 20],
      "outline" => ["h1"],
      "reading_order" => [1, 2],
      "contrast" => 7.3,
      "stress" => %{"overflow" => false},
      "diffs" => []
    })
  end

  defp sign(c, bundle) do
    {:ok, bytes} = ProofJCS.encode(bundle)
    :crypto.sign(:eddsa, :none, bytes, [c.private, :ed25519])
  end

  defp approve_token(c, jwt) do
    bundle = bundle(c.id, jwt)
    ProofVerifier.approve(bundle, sign(c, bundle), jwt)
  end

  defp approve(c), do: approve(c, c.bundle)
  defp approve(c, bundle), do: ProofVerifier.approve(bundle, sign(c, bundle), c.jwt)

  defp activate(receipt, current \\ @current),
    do: ProofVerifier.activate(receipt, fn -> {:ok, current} end, &publish/1)

  defp publish(bundle) do
    assert Repo.in_transaction?()
    {:ok, bundle["release_id"]}
  end
end
