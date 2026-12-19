defmodule Barkpark.Vault.RuntimeConfig do
  @moduledoc """
  The `Barkpark.Vault` ciphers `config/runtime.exs` builds at boot, with the
  Cloak key rotation settings (docs/setup/SELF-HOST-OPERATIONS.md#cloak-key).

  Each ciphertext carries its cipher's tag, `"AES.GCM.V<version>"`. While
  `BARKPARK_CLOAK_KEY_PREVIOUS` holds the old key, a retired cipher tagged one
  version lower opens the rows sealed under it, and `Barkpark.Release.recloak/0`
  re-encrypts them under the current key.
  """

  @doc """
  The Vault ciphers for `cloak_key` (BARKPARK_CLOAK_KEY, or the dev/test
  fallback), reading BARKPARK_CLOAK_KEY_VERSION and BARKPARK_CLOAK_KEY_PREVIOUS
  from the environment. Raises with the fix when the settings do not fit.
  """
  @spec ciphers(String.t()) :: keyword()
  def ciphers(cloak_key) do
    version = version!()
    previous = previous()

    check_rotation!(previous, version)

    [default: cipher(cloak_key, version)] ++
      if(previous, do: [retired: cipher(previous, version - 1)], else: [])
  end

  defp version! do
    case Integer.parse(System.get_env("BARKPARK_CLOAK_KEY_VERSION", "1")) do
      {version, ""} when version >= 1 ->
        version

      _ ->
        raise """
        BARKPARK_CLOAK_KEY_VERSION must be a whole number of 1 or more.

        Leave it unset (1) until the first rotation, then raise it by one with
        each new BARKPARK_CLOAK_KEY. #{Barkpark.SetupDocs.see(:keys)}
        """
    end
  end

  defp previous do
    case System.get_env("BARKPARK_CLOAK_KEY_PREVIOUS") do
      nil -> nil
      val -> if String.trim(val) == "", do: nil, else: val
    end
  end

  defp check_rotation!(previous, version) do
    if previous && version < 2 do
      raise """
      BARKPARK_CLOAK_KEY_PREVIOUS is set, but BARKPARK_CLOAK_KEY_VERSION is #{version}.

      Raise BARKPARK_CLOAK_KEY_VERSION by one together with the new
      BARKPARK_CLOAK_KEY, so rows sealed under the previous key can still be read.
      #{Barkpark.SetupDocs.see(:keys)}
      """
    end

    # Once a rotation has started (BARKPARK_CLOAK_KEY_PREVIOUS or
    # BARKPARK_CLOAK_KEY_VERSION set) the new key must be a real one: set, the
    # base64 of at least 32 random bytes (openssl rand -base64 32), and not the
    # previous key again, which would quietly keep the key being retired. The
    # previous key is the old one as it was, so it is only held to the
    # 32-character floor bp instance check sets. Neither setting set: the key is
    # used as before, whatever its shape, so an existing instance boots unchanged.
    if previous || System.get_env("BARKPARK_CLOAK_KEY_VERSION") do
      check_keys!(System.get_env("BARKPARK_CLOAK_KEY"), previous)
    end

    :ok
  end

  defp check_keys!(current, previous) do
    cond do
      current == nil or String.trim(current) == "" ->
        raise """
        BARKPARK_CLOAK_KEY is not set, but BARKPARK_CLOAK_KEY_VERSION or
        BARKPARK_CLOAK_KEY_PREVIOUS is.

        A rotation needs the new key: generate one with openssl rand -base64 32.
        #{Barkpark.SetupDocs.see(:keys)}
        """

      not match?({:ok, <<_::binary-size(32), _::binary>>}, Base.decode64(current)) ->
        raise """
        BARKPARK_CLOAK_KEY must be the base64 encoding of at least 32 random bytes
        once BARKPARK_CLOAK_KEY_VERSION or BARKPARK_CLOAK_KEY_PREVIOUS is set.

        Generate one with openssl rand -base64 32. #{Barkpark.SetupDocs.see(:keys)}
        """

      previous && String.length(previous) < 32 ->
        raise """
        BARKPARK_CLOAK_KEY_PREVIOUS is shorter than 32 characters.

        It must be the old BARKPARK_CLOAK_KEY exactly as it was; check it was not
        cut off when it was copied. #{Barkpark.SetupDocs.see(:keys)}
        """

      previous && previous == current ->
        raise """
        BARKPARK_CLOAK_KEY_PREVIOUS is the same as BARKPARK_CLOAK_KEY.

        A rotation needs a new BARKPARK_CLOAK_KEY (openssl rand -base64 32); the
        old key goes in BARKPARK_CLOAK_KEY_PREVIOUS. #{Barkpark.SetupDocs.see(:keys)}
        """

      true ->
        :ok
    end
  end

  defp cipher(key, version) do
    {Cloak.Ciphers.AES.GCM,
     tag: "AES.GCM.V#{version}", key: :crypto.hash(:sha256, key), iv_length: 12}
  end
end
