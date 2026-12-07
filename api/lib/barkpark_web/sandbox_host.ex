defmodule BarkparkWeb.SandboxHost do
  @moduledoc """
  The sandbox host: a family of hostnames that serve untrusted bytes and never
  Studio.

  Barkifact pages (user-written HTML) run in a sandboxed frame on their own
  origin, one per page: `<label>.media.<host>` by default, for example
  `k3x9….media.guerrilla.barkpark.cloud` (Barkifact decision, 2026-12-06).
  The bare parent, `media.<host>`, is reserved the same way for the planned
  media-file host. A request for any of these hosts must never reach Studio,
  the API, the static files or the session: `BarkparkWeb.Plugs.SandboxHost`
  answers it before any of them run.

  ## Configuration

  The family is a host template with exactly one `{label}` placeholder as its
  whole first label, resolved at runtime in this order:

    1. `BARKPARK_SANDBOX_HOST` (`off` turns the family off);
    2. `config :barkpark, :sandbox_host` (dev and test: `{label}.media.localhost`);
    3. derived from the endpoint's URL host: `{label}.media.<host>`, so every
       prod box reserves the family without a config line.

  A later move to a separate registrable domain (`{label}.barkpark.media`) is
  the env var. `boot_check!/0` (called from `Barkpark.Application.start/2`)
  refuses an explicit template that does not parse or whose family holds the
  Studio host; a derived one that does not parse (a port or an IP in the URL
  host) turns the family off with a warning instead.

  ## What matches

    * `<label>.<suffix>`, where `<label>` is ONE DNS label of lower-case
      letters, digits and inner hyphens (1 to 63 characters) →
      `{:page, label}`;
    * the bare `<suffix>` (the `media.<host>` parent) → `:parent`;
    * anything else → `:nomatch`. A deeper name (`a.b.<suffix>`) does not
      match as a page; it is refused as part of the family (`:other`), so no
      name under the suffix can fall through to Studio.

  Host comparison is case-insensitive and ignores a trailing dot. The port
  is not part of `conn.host`.
  """

  @label ~r/\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\z/
  # Final DNS label that WHATWG URL parsers treat as an IPv4 number ("ends in a
  # number" checker: all ASCII digits, or `0x` followed by zero or more hex
  # digits). Prefixing `<label>.media.` onto such a host produces an invalid
  # browser URL (`ERR_INVALID_URL`).
  @numeric_tld ~r/\A(?:[0-9]+|0x[0-9a-f]*)\z/

  @type match :: {:page, String.t()} | :parent | :other | :nomatch

  @doc "The template in effect (see Configuration), or nil when the family is off."
  @spec template() :: String.t() | nil
  def template do
    case explicit() do
      :off -> nil
      t when is_binary(t) -> t
      nil -> configured_or_derived()
    end
  end

  defp explicit do
    case System.get_env("BARKPARK_SANDBOX_HOST") |> to_string() |> String.trim() do
      "" -> nil
      v -> if String.downcase(v) == "off", do: :off, else: v
    end
  end

  defp configured_or_derived do
    case Application.fetch_env(:barkpark, :sandbox_host) do
      {:ok, t} when is_binary(t) and t != "" -> t
      {:ok, _off} -> nil
      :error -> derived()
    end
  end

  defp derived do
    with host when is_binary(host) <- studio_host(),
         true <- derivable_host?(host),
         t = "{label}.media." <> host,
         s when is_binary(s) <- suffix(t) do
      t
    else
      _ -> nil
    end
  end

  defp studio_host do
    case Application.get_env(:barkpark, BarkparkWeb.Endpoint)[:url] do
      url when is_list(url) -> url |> Keyword.get(:host) |> then(&(&1 && String.trim(&1)))
      _ -> nil
    end
  end

  @doc """
  The boot check (`Barkpark.Application.start/2`). Raises when an explicit
  `BARKPARK_SANDBOX_HOST` does not parse or its family holds the Studio host;
  warns when a derived template is unusable or a `check_origin` entry covers
  the family. Returns the template in effect.
  """
  @spec boot_check!() :: String.t() | nil
  def boot_check! do
    host = studio_host()
    origins = List.wrap(Application.get_env(:barkpark, BarkparkWeb.Endpoint)[:check_origin])
    origins = Enum.filter(origins, &is_binary/1)

    case explicit() do
      :off ->
        nil

      t when is_binary(t) ->
        warn_origins(validate!(t, host, origins), t)
        t

      nil ->
        t = configured_or_derived()

        if is_nil(t) and is_binary(host) and
             not Application.get_env(:barkpark, :sandbox_host_quiet, false) do
          require Logger

          Logger.warning(
            "the endpoint host #{inspect(host)} gives no usable sandbox host family; it is off. " <>
              "Set BARKPARK_SANDBOX_HOST={label}.media.<host> to turn it on."
          )
        end

        if t, do: warn_origins(validate!(t, host, origins), t)
        t
    end
  end

  defp warn_origins([], _t), do: :ok

  defp warn_origins(covering, t) do
    require Logger

    Logger.warning(
      "check_origin entries #{inspect(covering)} cover the sandbox host family #{inspect(t)}; " <>
        "narrow them so no sandbox origin is ever trusted."
    )
  end

  @doc """
  The suffix every sandbox host ends with (`media.<host>`), or nil when the
  template is unset or invalid.
  """
  @spec suffix() :: String.t() | nil
  def suffix do
    t = template()

    # Read on every request on every host, so the parsed suffix is cached per
    # template: a changed template (a test, a reconfigured box) re-parses once.
    case :persistent_term.get({__MODULE__, :suffix}, :unset) do
      {^t, cached} ->
        cached

      _ ->
        parsed = suffix(t)
        :persistent_term.put({__MODULE__, :suffix}, {t, parsed})
        parsed
    end
  end

  @doc false
  def suffix("{label}." <> rest) do
    rest = normalize(rest)
    if valid_suffix?(rest), do: rest, else: nil
  end

  def suffix(_), do: nil

  @doc "Classify a request host against the configured family."
  @spec match(String.t() | nil) :: match()
  def match(host), do: match(host, suffix())

  @doc false
  @spec match(String.t() | nil, String.t() | nil) :: match()
  def match(_host, nil), do: :nomatch
  def match(nil, _suffix), do: :nomatch

  def match(host, suffix) when is_binary(host) do
    host = normalize(host)

    cond do
      host == suffix ->
        :parent

      String.ends_with?(host, "." <> suffix) ->
        label = binary_part(host, 0, byte_size(host) - byte_size(suffix) - 1)

        if Regex.match?(@label, label), do: {:page, label}, else: :other

      true ->
        :nomatch
    end
  end

  @doc """
  The host for one page label under the configured template, or nil when the
  family is off or the label is not a single valid DNS label.
  """
  @spec host_for(String.t()) :: String.t() | nil
  def host_for(label) when is_binary(label) do
    with s when is_binary(s) <- suffix(),
         true <- Regex.match?(@label, label) do
      label <> "." <> s
    else
      _ -> nil
    end
  end

  @doc """
  True when an `Origin` value (`scheme://host[:port]`) names a sandbox host.
  CORS and the socket `check_origin` lists must never admit one.
  """
  @spec origin?(String.t() | nil) :: boolean()
  def origin?(origin) when is_binary(origin) do
    case URI.parse(origin) do
      %URI{host: host} when is_binary(host) -> match(host) != :nomatch
      _ -> false
    end
  end

  def origin?(_), do: false

  @doc """
  Refuse a configuration that would let untrusted bytes near Studio. Called
  from `config/runtime.exs` at boot with the template, the Studio host and
  the `check_origin` list. Raises when:

    * a non-nil template does not parse (`{LABEL}.x`, `*.media.x`, a bare
      TLD): a typo must not silently turn the family off;
    * the Studio host itself is in the family (`{label}.barkpark.cloud` would
      make `guerrilla.barkpark.cloud` a page host).

  Returns the list of `check_origin` entries that cover the family (a
  wildcard such as `https://*.barkpark.cloud`, or a sandbox host itself), for
  the caller to warn about: a sandboxed frame sends `Origin: null`, so such an
  entry admits no browser page today, but it is wider than it should be.
  """
  @spec validate!(String.t() | nil, String.t() | nil, [String.t()]) :: [String.t()]
  def validate!(nil, _studio_host, _origins), do: []

  def validate!(template, studio_host, origins) when is_binary(template) do
    suffix =
      suffix(template) ||
        raise ArgumentError,
              "BARKPARK_SANDBOX_HOST #{inspect(template)} is not a host template: it must be " <>
                "`{label}.` followed by at least two DNS labels, e.g. {label}.media.example.com"

    if is_binary(studio_host) and match(studio_host, suffix) != :nomatch do
      raise ArgumentError,
            "the Studio host #{inspect(studio_host)} is inside the sandbox host family " <>
              "#{inspect(template)}: untrusted pages would be served on Studio's own host"
    end

    Enum.filter(origins, &origin_covers_family?(&1, suffix))
  end

  defp origin_covers_family?(origin, suffix) when is_binary(origin) do
    host =
      origin
      |> String.replace(~r{\A[a-z]+:}i, "")
      |> String.trim_leading("/")
      |> String.split([":", "/"], parts: 2)
      |> hd()
      |> normalize()

    case host do
      "*." <> base -> suffix == base or String.ends_with?(suffix, "." <> base)
      _ -> match(host, suffix) != :nomatch
    end
  end

  defp origin_covers_family?(_origin, _suffix), do: false

  defp normalize(host), do: host |> String.downcase() |> String.trim_trailing(".")

  # Reject IP literals (IPv4 dotted-quad/shorthand, bare or bracketed IPv6) and
  # hosts whose final label is a WHATWG numeric/hex TLD before deriving
  # `{label}.media.<host>`, so IP-literal deployments (e.g. embedded `PHX_HOST=127.0.0.1`)
  # warn cleanly and leave the sandbox host family off.
  defp derivable_host?(host) when is_binary(host) do
    normalized = normalize(host)

    normalized != "" and
      not ip_literal?(normalized) and
      not numeric_tld?(normalized |> String.split(".") |> List.last())
  end

  defp ip_literal?(host) when is_binary(host) do
    candidate = host |> normalize() |> unwrap_brackets()
    match?({:ok, _}, :inet.parse_address(String.to_charlist(candidate)))
  end

  defp unwrap_brackets("[" <> rest) do
    if String.ends_with?(rest, "]"),
      do: binary_part(rest, 0, byte_size(rest) - 1),
      else: "[" <> rest
  end

  defp unwrap_brackets(host), do: host

  defp numeric_tld?(label) when is_binary(label), do: Regex.match?(@numeric_tld, label)

  # At least two labels, each a valid DNS label, and never an IP literal or a
  # WHATWG numeric-ending suffix (`{label}.media.127.0.0.1`, `{label}.media.0x7f000001`),
  # so a template can never make the suffix a bare TLD (`{label}.com`) or an
  # invalid browser hostname.
  defp valid_suffix?(suffix) do
    labels = String.split(suffix, ".")

    length(labels) >= 2 and
      Enum.all?(labels, &Regex.match?(@label, &1)) and
      not ip_literal?(suffix) and
      not numeric_tld?(List.last(labels))
  end
end
