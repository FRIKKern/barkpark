defmodule Barkpark.Tenancy.WorkspaceBundle.CopyText do
  @moduledoc """
  Reading a bundle member, which is `COPY … TO STDOUT` text: one row per
  line, fields split by a tab, `\\N` for SQL NULL, and tab, newline and
  backslash inside a value escaped with a backslash.

  `DatasetRemap` reads a member's rows to remap them, and `LinkHrefCheck`
  to look for link addresses a write refuses, before anything is written.

  ## One reading, the one Postgres makes (#36451)

  `COPY … FROM STDIN` also ends a row at a bare carriage return (`\\r` or
  `\\r\\n`), and reads a backslash before a newline as a newline inside the
  value. Rows split here only at a bare `\\n`, so such a member would read
  one way here and another way in Postgres, and every check that runs on
  these rows could be steered past. `COPY … TO STDOUT` never writes either
  shape: it escapes a carriage return as `\\r` and a newline as `\\n`. So
  `rows/1` refuses a member holding a bare carriage return, or a line that
  ends in an odd number of backslashes, with `InvalidBundleError`.

  The same holds between fields (R3). Postgres reads a backslash before a
  bare tab as a tab inside the value, so it sees one field where this
  splits two, and every later field shifts. `COPY … TO STDOUT` escapes a tab
  as `\\t` and a backslash as `\\\\`, so a field it writes never ends in an
  odd number of backslashes. `rows/1` refuses any field that does, which
  closes the shape for every reader of these rows.
  """

  alias Barkpark.Tenancy.WorkspaceBundle.InvalidBundleError

  # A test proves the post-write strip alone by turning the refusal off.
  # Resolved at compile time: outside `MIX_ENV=test` the refusal always runs.
  @test_env Mix.env() == :test

  @doc """
  The rows of a member as lists of raw fields, from an enumerable of chunks.
  COPY text escapes tab and newline inside a value, so a bare tab separates
  fields and a bare newline ends a row, whatever the chunk boundaries were.
  Raises `InvalidBundleError` on a row Postgres would split or join
  differently (see the moduledoc).
  """
  @spec rows(Enumerable.t()) :: Enumerable.t()
  def rows(source) do
    refuse? = refuse_ambiguous?()

    source
    |> Stream.transform(
      fn -> "" end,
      fn chunk, buffer ->
        parts = String.split(buffer <> IO.iodata_to_binary(chunk), "\n")
        {complete, [rest]} = Enum.split(parts, -1)
        {complete, rest}
      end,
      fn
        "" -> {[], ""}
        rest -> {[rest], ""}
      end,
      fn _ -> :ok end
    )
    |> Stream.reject(&(&1 == ""))
    |> Stream.with_index(1)
    |> Stream.map(fn {line, n} ->
      fields = String.split(line, "\t")
      if refuse?, do: unambiguous!(line, fields, n)
      fields
    end)
  end

  if @test_env do
    defp refuse_ambiguous?,
      do: not Application.get_env(:barkpark, :copy_text_accept_ambiguous_rows, false)
  else
    defp refuse_ambiguous?, do: true
  end

  defp unambiguous!(line, fields, n) do
    last = length(fields) - 1

    cond do
      String.contains?(line, "\r") ->
        ambiguous!(n, "a raw carriage return, which ends a row for Postgres")

      odd_backslashes_at_end?(List.last(fields)) ->
        ambiguous!(n, "a backslash before its newline, which Postgres reads as part of the value")

      Enum.any?(Enum.take(fields, last), &odd_backslashes_at_end?/1) ->
        ambiguous!(n, "a backslash before a tab, which Postgres reads as a tab inside the value")

      true ->
        :ok
    end
  end

  defp odd_backslashes_at_end?(line),
    do: line |> trailing_backslashes(byte_size(line), 0) |> rem(2) == 1

  defp trailing_backslashes(line, at, n) when at > 0 do
    case :binary.at(line, at - 1) do
      ?\\ -> trailing_backslashes(line, at - 1, n + 1)
      _ -> n
    end
  end

  defp trailing_backslashes(_line, _at, n), do: n

  # `copy_rows_unreadable`, as `LinkHrefCheck` names a member it cannot split.
  defp ambiguous!(n, what) do
    raise InvalidBundleError,
      code: "copy_rows_unreadable",
      message:
        "bundle member row #{n} holds #{what}; an export never writes one, " <>
          "so its rows cannot be read as Postgres would load them"
  end

  @doc """
  The decoded value of field `i`: `nil` for SQL NULL, otherwise the text
  with COPY's backslash escapes undone.
  """
  @spec value([String.t()], non_neg_integer()) :: String.t() | nil
  def value(fields, i) do
    case Enum.at(fields, i) do
      "\\N" -> nil
      nil -> nil
      raw -> unescape(raw)
    end
  end

  @doc "A value as a COPY text field: backslash, tab, newline and return escaped."
  @spec escape(String.t()) :: String.t()
  def escape(value) when is_binary(value) do
    value
    |> String.replace("\\", "\\\\")
    |> String.replace("\t", "\\t")
    |> String.replace("\n", "\\n")
    |> String.replace("\r", "\\r")
  end

  defp unescape(raw) do
    if String.contains?(raw, "\\") do
      Regex.replace(~r/\\(x[0-9a-fA-F]{1,2}|[0-7]{1,3}|.)/s, raw, fn _, esc ->
        case esc do
          "b" -> "\b"
          "f" -> "\f"
          "n" -> "\n"
          "r" -> "\r"
          "t" -> "\t"
          "v" -> "\v"
          "x" <> hex -> <<String.to_integer(hex, 16)>>
          <<d, _::binary>> = oct when d in ?0..?7 -> <<String.to_integer(oct, 8)>>
          other -> other
        end
      end)
    else
      raw
    end
  end
end
