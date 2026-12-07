defmodule Barkpark.Plugins.Grip.Rerun.Sed do
  @moduledoc """
  The sed script scanner behind `Barkpark.Plugins.Grip.Rerun`'s screen, ported
  from screen.mjs's screenSedScript: only `p P = q Q d D n N` and a w-less,
  e-less `s///` are read-only. A bracket expression holding the delimiter is
  ambiguous across seds and refused. Pure. Split out to keep `Rerun` under the
  repository's 2000-line file cap.
  """

  @doc "`:ok`, or `{:error, why}` when a sed script is not a read-only print form."
  def scan(script), do: sed_scan(script)

  defp sed_scan(<<>>), do: :ok
  defp sed_scan(<<c, rest::binary>>) when c in [?\s, ?\t, ?;], do: sed_scan(rest)

  defp sed_scan(script) do
    case sed_addresses(script) do
      {:ok, rest} -> rest |> String.replace(~r/^[\s!]*/, "") |> sed_command()
      error -> error
    end
  end

  defp sed_addresses(script) do
    case sed_address(script) do
      {:ok, "," <> more} -> sed_address(more)
      other -> other
    end
  end

  defp sed_address(<<c, _::binary>> = s) when c in ?0..?9, do: {:ok, trim_digits(s)}
  defp sed_address("$" <> rest), do: {:ok, rest}
  defp sed_address("/" <> rest), do: sed_regex(rest, ?/)
  defp sed_address(<<?\\, d, rest::binary>>), do: sed_regex(rest, d)
  defp sed_address(s), do: {:ok, s}

  defp trim_digits(s), do: String.replace(s, ~r/^\d+/, "")

  # Advance past a `d`-delimited span honouring backslash escapes.
  defp sed_delimited(<<?\\, _, rest::binary>>, d), do: sed_delimited(rest, d)
  defp sed_delimited(<<d, rest::binary>>, d), do: {:ok, rest}
  defp sed_delimited(<<_, rest::binary>>, d), do: sed_delimited(rest, d)
  defp sed_delimited(<<>>, _d), do: {:error, "address or s/// is unterminated"}

  # A REGEX part (address, s/// pattern). A bracket expression is skipped
  # whole, and one that holds the delimiter is refused: POSIX/BSD sed read
  # `[/]` as a literal `/`, other seds end the regex there — so `s/[/]/g;s|a|/w
  # f|` is two harmless commands to one sed and a FILE WRITE to the other.
  defp sed_regex(<<?\\, _, rest::binary>>, d), do: sed_regex(rest, d)
  defp sed_regex(<<d, rest::binary>>, d), do: {:ok, rest}
  defp sed_regex(<<?[, rest::binary>>, d), do: rest |> bracket_start() |> sed_bracket(d)
  defp sed_regex(<<_, rest::binary>>, d), do: sed_regex(rest, d)
  defp sed_regex(<<>>, _d), do: {:error, "address or s/// is unterminated"}

  defp bracket_start("^" <> rest), do: bracket_first(rest)
  defp bracket_start(rest), do: bracket_first(rest)
  defp bracket_first("]" <> rest), do: rest
  defp bracket_first(rest), do: rest

  defp sed_bracket(<<?[, c, rest::binary>>, d) when c in ~c":.=", do: sed_class(rest, c, d)
  defp sed_bracket(<<?], rest::binary>>, d), do: sed_regex(rest, d)
  defp sed_bracket(<<d, _::binary>>, d), do: {:error, "a bracket expression holds the delimiter"}
  defp sed_bracket(<<_, rest::binary>>, d), do: sed_bracket(rest, d)
  defp sed_bracket(<<>>, _d), do: {:error, "bracket expression is unterminated"}

  defp sed_class(<<c, ?], rest::binary>>, c, d), do: sed_bracket(rest, d)
  defp sed_class(<<_, rest::binary>>, c, d), do: sed_class(rest, c, d)
  defp sed_class(<<>>, _c, _d), do: {:error, "character class is unterminated"}

  defp sed_command(<<>>), do: :ok

  defp sed_command(<<c, rest::binary>>) when c in ~c"pP=qQdDnN" do
    rest |> String.replace(~r/^[\s\d]*/, "") |> sed_scan()
  end

  defp sed_command(<<?s, d, rest::binary>>) when d not in ~c" \t\\\n" do
    with {:ok, rest} <- sed_regex(rest, d),
         {:ok, rest} <- sed_delimited(rest, d) do
      [flags] = Regex.run(~r/^[A-Za-z0-9]*/, rest)
      after_flags = binary_part(rest, byte_size(flags), byte_size(rest) - byte_size(flags))
      sed_subst_flags(flags, after_flags)
    end
  end

  defp sed_command(<<c, _::binary>>) do
    {:error, "script command #{inspect(<<c>>)} is not a read-only print form"}
  end

  defp sed_subst_flags(flags, rest) do
    cond do
      String.contains?(flags, "e") -> {:error, "s///e EXECUTES its result as a command"}
      String.contains?(flags, "w") -> {:error, "s///w WRITES to a file"}
      Regex.match?(~r/^[gpim0-9]*$/, flags) -> sed_scan(rest)
      true -> {:error, "s/// flag #{inspect(flags)} is not read-only"}
    end
  end
end
