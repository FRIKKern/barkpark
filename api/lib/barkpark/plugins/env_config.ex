defmodule Barkpark.Plugins.EnvConfig do
  @moduledoc """
  Translates the `BARKPARK_PLUGINS` OS environment variable into the value
  `runtime.exs` feeds to `config :barkpark, :plugins`.

  This is the runtime counterpart to `bp setup`'s plugin selection: whatever
  the operator picked lands in `.env` as `BARKPARK_PLUGINS=...`, and this
  helper maps that string onto the `:barkpark, :plugins` kill-switch the
  `Barkpark.Plugins.Registry` already understands.

  When `BARKPARK_PLUGINS_MODE` is unset, `default` or `normal`, the registry
  kill switch works as follows:

    * env UNSET (`nil`)        -> `:unset`. Caller must NOT set `:plugins`,
      so the registry discovers every plugin from disk. This is the
      fresh-install / production default — do not collapse it to `[]`.
    * env empty string (`""`)  -> `[]`. The kill switch: register no plugins.
    * env `"bulldocs,onixedit"` -> `["bulldocs", "onixedit", "media", "indx"]`.
      Whitelist mode; each name is trimmed and blank entries are dropped.

  Whitelist mode implicitly unions `"media"`: media is a real registry plugin
  (priv/plugins/media) but the `bp setup` picker hides it as core, so an
  emitted whitelist never names it — and any whitelist that omits `media`
  would silently kill the media schemas. The kill switch stays truly empty.

  It unions `"indx"` for the same reason: Indx ran on every box before it had a
  manifest (`priv/plugins/indx`), so a list written before then never names it.

  With `BARKPARK_PLUGINS_MODE=exact`, only explicitly named plugins are enabled.
  An unset or empty list or `none` enables no plugins. Unknown names stop boot.
  """

  alias Barkpark.Plugins.Registry.Discovery

  @doc """
  Parses `BARKPARK_PLUGINS` using `BARKPARK_PLUGINS_MODE`.

  Returns `:unset` for discovery or a list of plugin names for the registry.
  Raises `ArgumentError` for an invalid mode or unknown names in exact mode.
  """
  @spec parse(String.t() | nil) :: :unset | [String.t()]
  def parse(raw) do
    case System.get_env("BARKPARK_PLUGINS_MODE") do
      mode when mode in [nil, "default", "normal"] ->
        parse_normal(raw)

      "exact" ->
        raw |> names() |> exact_plugins()

      mode ->
        raise ArgumentError,
              "Invalid BARKPARK_PLUGINS_MODE=#{inspect(mode)}. Expected default, normal or exact."
    end
  end

  defp parse_normal(nil), do: :unset

  defp parse_normal(raw) do
    raw
    |> names()
    |> union_always_on("media")
    |> union_always_on("indx")
  end

  defp names(nil), do: []

  defp names(raw) do
    raw
    |> String.split(",")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp exact_plugins([]), do: []
  defp exact_plugins(["none"]), do: []

  defp exact_plugins(names) do
    known = MapSet.new(Discovery.manifest_index(), & &1.name)

    case Enum.reject(names, &MapSet.member?(known, &1)) do
      [] ->
        names

      unknown ->
        raise ArgumentError, "Unknown plugin names in BARKPARK_PLUGINS: #{inspect(unknown)}"
    end
  end

  # Media and Indx are unioned into every non-empty whitelist so an operator
  # (or bp) listing plugins never silently disables them. `[]` passes through
  # untouched — the kill switch must stay empty.
  defp union_always_on([], _name), do: []
  defp union_always_on(names, name), do: if(name in names, do: names, else: names ++ [name])
end
