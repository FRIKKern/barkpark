defmodule Barkpark.Plugins.Sheets.TextSplit do
  @moduledoc """
  `TEXTBEFORE`, `TEXTAFTER` and `TEXTSPLIT` for the Sheets formula engine, with
  Excel's arguments and errors. The engine's call fallthrough hands calls here
  with an `eval` closure (an argument is evaluated only when read) and its text
  coercion. A delimiter may be an array literal (`{",",";"}`): any text in it
  matches, the longest first. Other array arguments read their top-left value.

    * `TEXTBEFORE/TEXTAFTER(text, delimiter, [instance_num], [match_mode],
      [match_end], [if_not_found])` — a negative instance counts from the end;
      no match is `if_not_found`, else `#N/A`; instance 0 or past the text's
      length is `#VALUE!`.
    * `TEXTSPLIT(text, col_delimiter, [row_delimiter], [ignore_empty],
      [match_mode], [pad_with])` — spills like `SEQUENCE`; short rows pad with
      `#N/A`. No delimiter, or nothing left to show, is `#VALUE!` (Excel's
      `#CALC!`, which this engine does not have).
  """

  @names ~w(TEXTBEFORE TEXTAFTER TEXTSPLIT)

  # The engine's array guard (`@array_cap` in Engine): a split past this many
  # cells is #NUM!.
  @array_cap 100_000

  @value {:error, "#VALUE!"}

  @doc "Signatures for `Engine.function_specs/0`, in its shape."
  def function_specs do
    around = args(~w(text delimiter), ~w(instance_num match_mode match_end if_not_found))

    [
      %{
        name: "TEXTBEFORE",
        args: around,
        doc: "Returns the text before a delimiter; a negative instance counts from the end."
      },
      %{
        name: "TEXTAFTER",
        args: around,
        doc: "Returns the text after a delimiter; a negative instance counts from the end."
      },
      %{
        name: "TEXTSPLIT",
        args: args(~w(text col_delimiter), ~w(row_delimiter ignore_empty match_mode pad_with)),
        doc: "Splits text into columns and rows at delimiters, as an array that spills."
      }
    ]
  end

  defp args(req, opt), do: Enum.map(req, &arg(&1, false)) ++ Enum.map(opt, &arg(&1, true))
  defp arg(name, opt?), do: %{name: name, optional: opt?, variadic: false}

  @doc "Evaluates one call; another name or a wrong argument count is `#VALUE!`."
  def call(name, args, eval, to_text) when name in @names and length(args) in 2..6 do
    r = {List.to_tuple(args), eval, to_text}
    if name == "TEXTSPLIT", do: split(r), else: around(name, r)
  end

  def call(_name, _args, _eval, _to_text), do: @value

  # ── TEXTBEFORE / TEXTAFTER ──────────────────────────────────────────────────

  defp around(name, r) do
    with t when is_binary(t) <- text(r, 0),
         {:ok, ds} <- delims(r, 1),
         {:ok, n} <- int(r, 2, 1),
         {:ok, ci?} <- flag(r, 3),
         {:ok, at_end?} <- flag(r, 4) do
      cond do
        n == 0 or abs(n) > String.length(t) -> @value
        "" in ds -> empty_delimiter(name, t, n)
        true -> t |> matches(ds, ci?) |> with_end(t, n, at_end?) |> pick(n) |> cut(name, t, r)
      end
    end
  end

  defp empty_delimiter("TEXTBEFORE", t, n), do: if(n > 0, do: "", else: t)
  defp empty_delimiter("TEXTAFTER", t, n), do: if(n > 0, do: t, else: "")

  # Byte {start, length} of every match, left to right, never overlapping.
  defp matches(t, ds, ci?) do
    ds |> regex(ci?) |> Regex.scan(t, return: :index) |> Enum.map(&hd/1)
  end

  defp with_end(ms, _t, _n, false), do: ms
  defp with_end(ms, t, n, true) when n > 0, do: ms ++ [{byte_size(t), 0}]
  defp with_end(ms, _t, _n, true), do: [{0, 0} | ms]

  # Enum.at counts a negative index from the end, as instance_num does.
  defp pick(ms, n) when n > 0, do: Enum.at(ms, n - 1)
  defp pick(ms, n), do: Enum.at(ms, n)

  defp cut(nil, _name, _t, r), do: optional(r, 5, {:error, "#N/A"})
  defp cut({pos, _len}, "TEXTBEFORE", t, _r), do: binary_part(t, 0, pos)

  defp cut({pos, len}, "TEXTAFTER", t, _r),
    do: binary_part(t, pos + len, byte_size(t) - pos - len)

  # ── TEXTSPLIT ───────────────────────────────────────────────────────────────

  defp split(r) do
    with t when is_binary(t) <- text(r, 0),
         {:ok, cols} <- delims(r, 1),
         {:ok, rows} <- delims(r, 2),
         {:ok, skip?} <- flag(r, 3),
         {:ok, ci?} <- flag(r, 4) do
      cols = Enum.reject(cols, &(&1 == ""))
      rows = Enum.reject(rows, &(&1 == ""))

      grid =
        t
        |> pieces(rows, ci?, skip?)
        |> Enum.map(&pieces(&1, cols, ci?, skip?))
        |> Enum.reject(&(&1 == []))

      width = grid |> Enum.map(&length/1) |> Enum.max(fn -> 0 end)

      cond do
        cols == [] and rows == [] -> @value
        width == 0 -> @value
        length(grid) * width > @array_cap -> {:error, "#NUM!"}
        true -> {:array, pad(grid, width, r)}
      end
    end
  end

  defp pieces(s, [], _ci?, _skip?), do: [s]

  defp pieces(s, ds, ci?, skip?) do
    parts = Regex.split(regex(ds, ci?), s)
    if skip?, do: Enum.reject(parts, &(&1 == "")), else: parts
  end

  defp pad(grid, width, r) do
    if Enum.all?(grid, &(length(&1) == width)) do
      grid
    else
      fill = optional(r, 5, {:error, "#N/A"})
      Enum.map(grid, &(&1 ++ List.duplicate(fill, width - length(&1))))
    end
  end

  # ── arguments ───────────────────────────────────────────────────────────────

  # Any of the delimiters, longest first so "--" wins over "-" at one spot.
  defp regex(ds, ci?) do
    ds
    |> Enum.uniq()
    |> Enum.sort_by(&(-byte_size(&1)))
    |> Enum.map_join("|", &Regex.escape/1)
    |> Regex.compile!(if(ci?, do: "iu", else: "u"))
  end

  defp value({args, eval, _to_text}, i), do: eval.(elem(args, i))

  # if_not_found / pad_with: read only when needed, so an unused one never errors.
  defp optional({args, _eval, _to_text}, i, default) when i >= tuple_size(args), do: default
  defp optional(r, i, _default), do: scalar(value(r, i))

  defp text({_args, _eval, to_text} = r, i) do
    case scalar(value(r, i)) do
      {:error, _} = e -> e
      v -> to_text.(v)
    end
  end

  # One delimiter, or every text of an array literal. Absent is none at all.
  defp delims({args, _eval, _to_text}, i) when i >= tuple_size(args), do: {:ok, []}

  defp delims({_args, _eval, to_text} = r, i) do
    case value(r, i) do
      {:error, _} = e ->
        e

      {:array, rows} ->
        all = List.flatten(rows)

        case Enum.find(all, &match?({:error, _}, &1)) do
          nil -> {:ok, Enum.map(all, to_text)}
          e -> e
        end

      v ->
        {:ok, [to_text.(v)]}
    end
  end

  defp int({args, _eval, _to_text}, i, default) when i >= tuple_size(args),
    do: {:ok, default}

  defp int(r, i, _default) do
    case scalar(value(r, i)) do
      {:error, _} = e -> e
      :blank -> {:ok, 0}
      n when is_number(n) -> {:ok, trunc(n)}
      _ -> @value
    end
  end

  # A TRUE/FALSE argument through the engine's truthiness: a number is true
  # when non-zero, a blank is false, text is #VALUE!.
  defp flag({args, _eval, _to_text}, i) when i >= tuple_size(args), do: {:ok, false}

  defp flag(r, i) do
    case scalar(value(r, i)) do
      {:error, _} = e -> e
      b when is_boolean(b) -> {:ok, b}
      :blank -> {:ok, false}
      n when is_number(n) -> {:ok, n != 0}
      _ -> @value
    end
  end

  defp scalar({:array, [[v | _] | _]}), do: v
  defp scalar({:array, _}), do: :blank
  defp scalar(v), do: v
end
