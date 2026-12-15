defmodule Barkpark.Content.ProofVerifier do
  @moduledoc """
  Approves a judge's Ed25519 proof and spends it in the release transaction.

  Core configures this module under `:barkpark` with a map containing:

    * `:audience`, `:oidc_keys` (GitHub Actions kid to public RSA JWK map)
      and a private, stable `:receipt_secret` of at least 32 random bytes.
    * `:keys` (judge key ID to raw Ed25519 public key), `:revoked_keys`
      (list of IDs), and `:trust` (list of exact string-keyed rules).
      Each rule pins one repository_id, repository_owner_id, job_workflow_ref,
      job_workflow_sha, environment, project_id, dataset, key_id, code_hash
      and env_hash together. Never combine fields from separate rules.

  The judge signs the entire string-keyed JSON bundle, including the lowercase
  hex SHA-256 of the compact GitHub JWT in `oidc_sha256`. Times are Unix seconds.
  A manifest is an ordered list of document_id, revision, judge_version and
  content_hash maps. A nil expected_active_pointer means first publication.

  Persist the opaque receipt with the approval. It authenticates the proof and
  verified identity without retaining the bearer token. The scheduler needs
  only the receipt, even after GitHub rotates keys or the JWT expires.
  """

  alias Barkpark.Content.{ProofJCS, ReleaseProofUse}
  alias Barkpark.Repo

  @typep result :: {:ok, term()} | {:error, term()}

  @issuer "https://token.actions.githubusercontent.com"
  @salt "barkpark.release-proof.v1"
  @identity ~w(repository_id repository_owner_id job_workflow_sha job_workflow_ref environment)
  @pins ~w(project_id dataset key_id code_hash env_hash)
  @refs ~w(document_id revision judge_version content_hash)
  @current ~w(project_id dataset release_id manifest expected_active_pointer)
  @measurements ~w(laws boxes outline reading_order contrast stress diffs)

  @doc "Verify a raw Ed25519 signature and a live, signed OIDC token at receipt."
  @spec approve(map(), binary(), binary()) :: {:ok, binary()} | {:error, atom()}
  def approve(bundle, signature, jwt) do
    with {:ok, config} <- config(),
         :ok <- verify_bundle(bundle, signature, config),
         {:ok, claims} <- verify_oidc(jwt, bundle, config),
         :ok <- trusted(bundle, claims, config) do
      record = %{bundle: bundle, signature: signature, claims: claims}
      {:ok, Plug.Crypto.sign(config.receipt_secret, @salt, record, max_age: :infinity)}
    end
  end

  @doc """
  Spend an approval once, for either immediate or scheduled activation.

  Both callbacks run in the same Repo transaction. The release owner must
  lock and read the authoritative project_id, dataset, release_id, manifest
  and expected_active_pointer from the target release in `lock_current`.
  Return those fields as a string-keyed map in `{:ok, current}`. Derive the
  pointer from the active row and the manifest from current document refs.

  `publish` receives the verified bundle and must write the pointer in this
  transaction. An error from either callback rolls everything back.
  """
  @spec activate(binary(), (-> result()), (map() -> result())) :: result()
  def activate(receipt, lock_current, publish) do
    Repo.transact(fn ->
      with {:ok, current} <- lock_current.(),
           {:ok, config} <- config(),
           {:ok, %{bundle: bundle, signature: signature, claims: claims}} <-
             open_receipt(receipt, config),
           :ok <- verify_bundle(bundle, signature, config),
           :ok <- trusted(bundle, claims, config),
           :ok <- match_current(bundle, current),
           :ok <- spend(bundle, receipt) do
        publish.(bundle)
      end
    end)
  end

  defp config do
    case Application.get_env(:barkpark, __MODULE__) do
      %{
        receipt_secret: secret,
        audience: aud,
        oidc_keys: jwks,
        keys: keys,
        revoked_keys: revoked,
        trust: rules
      } = config
      when is_binary(secret) and byte_size(secret) >= 32 and is_binary(aud) and aud != "" and
             is_map(jwks) and is_map(keys) and is_list(revoked) and is_list(rules) ->
        {:ok, config}

      _ ->
        {:error, :unconfigured}
    end
  end

  defp open_receipt(receipt, config) when is_binary(receipt) do
    case Plug.Crypto.verify(config.receipt_secret, @salt, receipt) do
      {:ok, record} -> {:ok, record}
      _ -> {:error, :invalid_receipt}
    end
  end

  defp open_receipt(_, _), do: {:error, :invalid_receipt}

  if Mix.env() == :test do
    defp now(%{now: now}) when is_integer(now), do: now
  end

  defp now(_config), do: System.system_time(:second)

  defp verify_bundle(bundle, signature, config) do
    with :ok <- validate_bundle(bundle),
         {:ok, key} <- judge_key(bundle["key_id"], config),
         {:ok, message} <- ProofJCS.encode(bundle),
         :ok <- verify_signature(key, message, signature) do
      if bundle["expires_at"] > now(config),
        do: :ok,
        else: {:error, :expired_proof}
    end
  end

  defp validate_bundle(
         %{
           "status" => "pass",
           "manifest" => [_ | _] = manifest,
           "expires_at" => expires,
           "expected_active_pointer" => pointer
         } = bundle
       )
       when is_integer(expires) do
    if strings?(bundle, @pins ++ ~w(proof_id release_id oidc_sha256)) and
         byte_size(bundle["proof_id"]) <= 255 and
         (is_nil(pointer) or present?(pointer)) and
         Enum.all?(manifest, &strings?(&1, @refs)) and
         Enum.all?(@measurements, &(not is_nil(bundle[&1]))) do
      :ok
    else
      {:error, :invalid_bundle}
    end
  end

  defp validate_bundle(_), do: {:error, :invalid_bundle}

  defp strings?(map, fields), do: is_map(map) and Enum.all?(fields, &present?(map[&1]))

  defp present?(value),
    do:
      is_binary(value) and String.valid?(value) and String.trim(value) != "" and
        not String.contains?(value, <<0>>)

  defp judge_key(id, config) do
    case config.keys[id] do
      <<_::256>> = key ->
        if id in config.revoked_keys, do: {:error, :revoked_key}, else: {:ok, key}

      _ ->
        {:error, :unknown_key}
    end
  end

  defp verify_signature(key, message, signature) do
    if is_binary(signature) and byte_size(signature) == 64 and
         :crypto.verify(:eddsa, :none, message, signature, [key, :ed25519]),
       do: :ok,
       else: {:error, :invalid_signature}
  end

  defp verify_oidc(jwt, bundle, config) when is_binary(jwt) do
    now = now(config)

    with true <- bundle["oidc_sha256"] == Base.encode16(:crypto.hash(:sha256, jwt), case: :lower),
         [header, _, _] <- :binary.split(jwt, ".", [:global]),
         {:ok, json} <- Base.url_decode64(header, padding: false),
         {:ok, %{"alg" => "RS256", "kid" => kid}} when is_binary(kid) <- Jason.decode(json),
         %{"kty" => "RSA"} = jwk <- config.oidc_keys[kid],
         {true, payload, _} <- JOSE.JWS.verify_strict(JOSE.JWK.from_map(jwk), ["RS256"], jwt),
         {:ok, %{"iss" => @issuer, "aud" => aud, "iat" => iat, "exp" => exp} = claims} <-
           Jason.decode(payload),
         true <-
           aud == config.audience and is_integer(iat) and iat <= now and is_integer(exp) and
             exp > now,
         nbf when is_integer(nbf) and nbf <= now <- Map.get(claims, "nbf", iat),
         true <- strings?(claims, @identity) do
      {:ok, Map.take(claims, ["aud" | @identity])}
    else
      _ -> {:error, :invalid_oidc}
    end
  rescue
    # JOSE also raises on malformed compact encodings and invalid key material.
    _ -> {:error, :invalid_oidc}
  end

  defp verify_oidc(_, _, _), do: {:error, :invalid_oidc}

  defp trusted(bundle, claims, config) do
    rule = Map.merge(Map.take(bundle, @pins), Map.take(claims, @identity))

    if claims["aud"] == config.audience and rule in config.trust,
      do: :ok,
      else: {:error, :untrusted_proof}
  end

  defp match_current(bundle, current) do
    if is_map(current) and Map.take(bundle, @current) === Map.take(current, @current),
      do: :ok,
      else: {:error, :release_mismatch}
  end

  defp spend(bundle, receipt) do
    row = %{
      proof_id: bundle["proof_id"],
      project_id: bundle["project_id"],
      dataset: bundle["dataset"],
      release_id: bundle["release_id"],
      receipt: receipt,
      inserted_at: DateTime.utc_now()
    }

    case Repo.insert_all(ReleaseProofUse, [row],
           on_conflict: :nothing,
           conflict_target: :proof_id
         ) do
      {1, _} -> :ok
      {0, _} -> {:error, :proof_replayed}
    end
  end
end
