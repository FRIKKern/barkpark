defmodule Barkpark.Plugins.Sheets.TextSplit do
  @moduledoc """
  TEXTBEFORE, TEXTAFTER and TEXTSPLIT, kept out of the engine. The engine
  evaluates every argument to a scalar and hands them here with its own text
  coercion; the answer is a value, an `{:error, code}` or, for TEXTSPLIT, an
  `{:array, rows}` that spills like SEQUENCE.

  Excel's rules: `instance_num` counts matches from the start, or from the end
  when negative (0, or more than the text's length, is `#VALUE!`); `match_mode`
  0 matches case, 1 ignores it; `match_end` treats the end of the text (the
  start, for a negative instance) as a delimiter; a delimiter that is not
  there answers `if_not_found`, else `#N/A`. TEXTSPLIT pads short rows with
  `pad_with`, else `#N/A`. Each delimiter is one string: an array of
  delimiters is not read.

      iex> to_text = &to_string/1
      iex> Barkpark.Plugins.Sheets.TextSplit.call("TEXTBEFORE", ["a-b-c", "-", 2], to_text)
      "a-b"
      iex> Barkpark.Plugins.Sheets.TextSplit.call("TEXTAFTER", ["a-b-c", "-", -1], to_text)
      "c"
      iex> Barkpark.Plugins.Sheets.TextSplit.call("TEXTSPLIT", ["a,b;c", ",", ";"], to_text)
      {:array, [["a", "b"], ["c", {:error, "#N/A"}]]}
  """

  # The engine's array cap: a padded TEXTSPLIT grid larger than this is #NUM!.
  @array_cap 100_000
  @na {:error, "#N/A"}

  @doc """
  Evaluate `name` over already-evaluated scalar `args`. `to_text` is the
  engine's text coercion for the text and delimiter arguments.
  """
  @spec call(String.t(), [term()], (term() -> String.t())) :: term()
  def call(name, [text, delim | opts], to_text)
      when name in ["TEXTBEFORE", "TEXTAFTER"] and length(opts) <= 4 do
    [n, mode, at_end, if_not_found] = fill(opts, [1, 0, false, @na])

    with {:ok, [text, delim]} <- texts([text, delim], to_text),
         {:ok, n} <- int(n),
         {:ok, mode} <- mode(mode),
         {:ok, at_end?} <- bool(at_end) do
      if n == 0 or abs(n) > max(String.length(text), 1),
        do: {:error, "#VALUE!"},
        else: cut(name, text, delim, {n, mode, at_end?}, if_not_found)
    end
  end

  def call("TEXTSPLIT", [text, col_delim | opts], to_text) when length(opts) <= 4 do
    [row_delim, ignore_empty, mode, pad] = fill(opts, ["", false, 0, @na])

    with {:ok, [text, col_delim, row_delim]} <- texts([text, col_delim, row_delim], to_text),
         {:ok, ignore?} <- bool(ignore_empty),
         {:ok, mode} <- mode(mode) do
      text
      |> split(row_delim, mode, ignore?)
      |> Enum.map(&split(&1, col_delim, mode, ignore?))
      |> Enum.reject(&(&1 == []))
      |> grid(pad)
    end
  end

  def call(_name, _args, _to_text), do: {:error, "#VALUE!"}

  @doc "Signatures for the three functions, merged into `Engine.function_specs/0`."
  @spec function_specs() :: [map()]
  def function_specs do
    finds = ~w(instance_num match_mode match_end if_not_found)

    [
      spec("TEXTBEFORE", ~w(text delimiter), finds, "Returns the text before a delimiter."),
      spec("TEXTAFTER", ~w(text delimiter), finds, "Returns the text after a delimiter."),
      spec(
        "TEXTSPLIT",
        ~w(text col_delimiter),
        ~w(row_delimiter ignore_empty match_mode pad_with),
        "Splits text into columns and rows by delimiters, as a spilled array."
      )
    ]
  end

  defp spec(name, required, optional, doc) do
    args =
      Enum.map(required, &%{name: &1, optional: false, variadic: false}) ++
        Enum.map(optional, &%{name: &1, optional: true, variadic: false})

    %{name: name, args: args, doc: doc}
  end

  defp cut(name, text, delim, {n, mode, at_end?}, if_not_found) do
    found =
      cond do
        not at_end? -> matches(text, delim, mode, n)
        n > 0 -> matches(text, delim, mode, n) ++ [{byte_size(text), 0}]
        true -> [{0, 0} | matches(text, delim, mode, n)]
      end

    case Enum.at(found, if(n > 0, do: n - 1, else: n)) do
      nil -> if_not_found
      {at, _len} when name == "TEXTBEFORE" -> binary_part(text, 0, at)
      {at, len} -> binary_part(text, at + len, byte_size(text) - at - len)
    end
  end

  # Byte {offset, length} of every match, left to right, never overlapping. An
  # empty delimiter matches at the start (at the end, for a negative instance).
  defp matches(text, "", _mode, n),
    do: List.duplicate({if(n > 0, do: 0, else: byte_size(text)), 0}, abs(n))

  defp matches(text, delim, 0, _n), do: :binary.matches(text, delim)

  defp matches(text, delim, 1, _n),
    do: Enum.map(Regex.scan(any_case(delim), text, return: :index), &hd/1)

  defp split(text, delim, mode, ignore?) do
    parts =
      cond do
        delim == "" -> [text]
        mode == 0 -> String.split(text, delim)
        true -> Regex.split(any_case(delim), text)
      end

    if ignore?, do: Enum.reject(parts, &(&1 == "")), else: parts
  end

  defp any_case(delim), do: Regex.compile!(Regex.escape(delim), "iu")

  # Nothing left (every part was empty and ignored) is an empty array, as FILTER.
  defp grid(rows, pad) do
    width = rows |> Enum.map(&length/1) |> Enum.max(fn -> 0 end)

    if length(rows) * width > @array_cap,
      do: {:error, "#NUM!"},
      else: {:array, Enum.map(rows, &(&1 ++ List.duplicate(pad, width - length(&1))))}
  end

  defp fill(opts, defaults), do: opts ++ Enum.drop(defaults, length(opts))

  defp texts(vals, to_text) do
    case Enum.find(vals, &match?({:error, _}, &1)) do
      nil -> {:ok, Enum.map(vals, to_text)}
      e -> e
    end
  end

  defp int({:error, _} = e), do: e
  defp int(:blank), do: {:ok, 0}
  defp int(b) when is_boolean(b), do: {:ok, if(b, do: 1, else: 0)}
  defp int(n) when is_number(n), do: {:ok, trunc(n)}
  defp int(_), do: {:error, "#VALUE!"}

  defp mode(v) do
    case int(v) do
      {:ok, m} when m in [0, 1] -> {:ok, m}
      {:ok, _} -> {:error, "#VALUE!"}
      e -> e
    end
  end

  defp bool({:error, _} = e), do: e
  defp bool(b) when is_boolean(b), do: {:ok, b}
  defp bool(n) when is_number(n), do: {:ok, n != 0}
  defp bool(:blank), do: {:ok, false}
  defp bool(_), do: {:error, "#VALUE!"}
end
