defmodule Barkpark.Plugins.Sheets.Week do
  @moduledoc """
  The return types of WEEKDAY and WEEKNUM, and ISOWEEKNUM, kept out of the engine.

  WEEKDAY: 1 (default) Sun=1..Sat=7, 2 Mon=1..Sun=7, 3 Mon=0..Sun=6, and
  Excel's 11..17, which count 1..7 from a start day: 11 Monday, 12 Tuesday,
  13 Wednesday, 14 Thursday, 15 Friday, 16 Saturday, 17 Sunday.

  WEEKNUM: 1 (default) weeks start Sunday, 2 Monday, 11..17 the same start
  days as WEEKDAY's, all system 1 (week 1 is the week holding Jan 1), and
  21 the ISO week. ISOWEEKNUM(date) is WEEKNUM(date, 21).

  Any other type is #NUM! (a domain miss, not a type error). A fractional
  type truncates first.
  """

  @doc "The ISOWEEKNUM signature, in the shape of `Engine.function_specs/0`."
  @spec function_specs() :: [map()]
  def function_specs do
    [
      %{
        name: "ISOWEEKNUM",
        args: [%{name: "date", optional: false, variadic: false}],
        doc: "Returns the ISO week number of the year for a date."
      }
    ]
  end

  @doc """
  WEEKDAY of `date` for return `type`.

      iex> Barkpark.Plugins.Sheets.Week.weekday(~D[2026-12-04], 16)
      7
  """
  @spec weekday(Date.t(), integer()) :: integer() | {:error, String.t()}
  def weekday(date, 1), do: count_from(date, 7)
  def weekday(date, 2), do: count_from(date, 1)
  def weekday(date, 3), do: count_from(date, 1) - 1
  def weekday(date, type) when type in 11..17, do: count_from(date, type - 10)
  def weekday(_date, _type), do: num()

  @doc """
  WEEKNUM of `date` for return `type`.

      iex> Barkpark.Plugins.Sheets.Week.weeknum(~D[2027-01-01], 21)
      53
  """
  @spec weeknum(Date.t(), integer()) :: integer() | {:error, String.t()}
  def weeknum(date, 1), do: week_of(date, 7)
  def weeknum(date, 2), do: week_of(date, 1)
  def weeknum(date, type) when type in 11..17, do: week_of(date, type - 10)

  def weeknum(date, 21) do
    {_iso_year, week} = :calendar.iso_week_number({date.year, date.month, date.day})
    week
  end

  def weeknum(_date, _type), do: num()

  # 1..7 counted from `start` (Date.day_of_week numbering: 1 = Monday,
  # 7 = Sunday).
  defp count_from(date, start), do: Integer.mod(Date.day_of_week(date) - start, 7) + 1

  # System-1 week number: days into the year plus Jan 1's offset from the
  # week's start day.
  defp week_of(date, start) do
    {:ok, jan1} = Date.new(date.year, 1, 1)
    div(Date.day_of_year(date) - 1 + count_from(jan1, start) - 1, 7) + 1
  end

  defp num, do: {:error, "#NUM!"}
end
