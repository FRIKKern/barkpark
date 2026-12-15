defmodule BarkparkWeb.AgilityManifest do
  @moduledoc """
  Reads the Agility pin from `assets/agility/SOURCE.json`. `script` and
  `styles` name files in `priv/static/assets`, `integrity` is the script's
  SRI string, `contracts` lists supported host versions and `sha` is the
  source commit. Only the public fields leave the server.

  Releases ship `priv`, not the source tree, so include the pin at build
  time. An explicitly configured manifest path replaces that pin entirely.
  """
  alias BarkparkWeb.StaticAssets

  @source Path.expand("../../assets/agility/SOURCE.json", __DIR__)
  @external_resource @source
  @bundled_source File.read(@source)
  @algorithms %{"sha256" => :sha256, "sha384" => :sha384, "sha512" => :sha512}

  def load, do: load(:all)

  def public_asset?(name) when is_binary(name), do: match?({:ok, _}, load(name))

  defp load(requested) do
    with {:ok, bytes} <- source(),
         {:ok,
          %{
            "script" => script,
            "styles" => styles,
            "integrity" => integrity,
            "contracts" => contracts,
            "sha" => sha
          }} <- Jason.decode(bytes),
         true <- is_binary(sha) and Regex.match?(~r/\A[0-9a-f]{40}\z/, sha),
         true <- is_list(contracts) and "0.1" in contracts and Enum.all?(contracts, &version?/1),
         true <- is_list(styles) and Enum.all?(styles, &asset?(&1, [".css"])),
         # Avoid reading and hashing the bundle for unrelated Studio assets.
         true <- requested == :all or requested == script or requested in styles,
         true <- asset?(script, [".js", ".mjs"]) and verified?(script, integrity),
         [script_path | style_paths] = paths <- Enum.map([script | styles], &StaticAssets.path/1),
         true <- Enum.all?(paths, &String.starts_with?(&1, StaticAssets.prefix())) do
      {:ok,
       %{
         script: script_path,
         styles: style_paths,
         integrity: integrity,
         contracts: contracts,
         sha: sha
       }}
    else
      _ -> :error
    end
  end

  defp source do
    case Application.fetch_env(:barkpark, :agility_source_path) do
      {:ok, path} -> File.read(path)
      :error -> @bundled_source
    end
  end

  defp version?(version), do: is_binary(version) and Regex.match?(~r/\A\d+\.\d+\z/, version)

  defp asset?(name, extensions) do
    is_binary(name) and StaticAssets.valid_name?(name) and Path.extname(name) in extensions
  end

  defp verified?(script, integrity) do
    with true <- is_binary(integrity),
         [name, digest] <- String.split(integrity, "-", parts: 2),
         {:ok, algorithm} <- Map.fetch(@algorithms, name),
         {:ok, bytes} when bytes != "" <- File.read(StaticAssets.file(script)) do
      digest == Base.encode64(:crypto.hash(algorithm, bytes))
    else
      _ -> false
    end
  end
end
