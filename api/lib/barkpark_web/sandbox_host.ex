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

  `config :barkpark, :sandbox_host, "{label}.media.example.com"`, a host
  template with exactly one `{label}` placeholder as its whole first label.
  `config/runtime.exs` sets it from `BARKPARK_SANDBOX_HOST`, or derives
  `{label}.media.<PHX_HOST>` when that is unset. A later move to a separate
  registrable domain (`{label}.barkpark.media`) is this one setting. `nil` or
  an invalid template turns the family off: nothing matches.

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

  @type match :: {:page, String.t()} | :parent | :other | :nomatch

  @doc "The configured template, or nil when the sandbox host family is off."
  @spec template() :: String.t() | nil
  def template do
    case Application.get_env(:barkpark, :sandbox_host) do
      t when is_binary(t) and t != "" -> t
      _ -> nil
    end
  end

  @doc """
  The suffix every sandbox host ends with (`media.<host>`), or nil when the
  template is unset or invalid.
  """
  @spec suffix() :: String.t() | nil
  def suffix, do: suffix(template())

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

  defp normalize(host), do: host |> String.downcase() |> String.trim_trailing(".")

  # At least two labels, each a valid DNS label, so a template can never make
  # the suffix a bare TLD (`{label}.com`) and swallow unrelated hosts.
  defp valid_suffix?(suffix) do
    labels = String.split(suffix, ".")
    length(labels) >= 2 and Enum.all?(labels, &Regex.match?(@label, &1))
  end
end
