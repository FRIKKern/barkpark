defmodule Barkpark.Plugins.Sheets.Weeks do
  @moduledoc """
  The return types of WEEKDAY, WEEKNUM and ISOWEEKNUM, kept out of the engine.

  WEEKDAY: 1 (default) Sun=1..Sat=7, 2 Mon=1..Sun=7, 3 Mon=0..Sun=6, and
  11..17 count from 1 with the week starting Monday (11) through Sunday (17).
  WEEKNUM: 1 (default) weeks start Sunday, 2 Monday, 11..17 Monday through
  Sunday, all with week 1 holding Jan 1; 21 is the ISO week, which
  `ISOWEEKNUM(date)` answers. A fractional type truncates; any other type is
  #NUM! (a domain miss, not a type error).
  """

  @doc "Signatures for ISOWEEKNUM, in the shape of `Engine.function_specs/0`."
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

  @doc "The day of the week of `d` under a WEEKDAY return type."
  @spec weekday(Date.t(), number()) :: integer() | {:error, String.t()}
  def weekday(d, type) do
    dow = Date.day_of_week(d)

    case trunc(type) do
      1 -> count_from(dow, 7)
      2 -> dow
      3 -> dow - 1
      t when t in 11..17 -> count_from(dow, t - 10)
      _ -> {:error, "#NUM!"}
    end
  end

  @doc "The week number of `d` under a WEEKNUM return type."
  @spec weeknum(Date.t(), number()) :: integer() | {:error, String.t()}
  def weeknum(d, type) do
    case trunc(type) do
      1 -> week_of(d, 7)
      2 -> week_of(d, 1)
      t when t in 11..17 -> week_of(d, t - 10)
      21 -> elem(:calendar.iso_week_number({d.year, d.month, d.day}), 1)
      _ -> {:error, "#NUM!"}
    end
  end

  # 1..7 counted from `start_dow` (Date.day_of_week numbering: 1 = Monday,
  # 7 = Sunday).
  defp count_from(dow, start_dow), do: Integer.mod(dow - start_dow, 7) + 1

  # Week 1 holds Jan 1: days into the year plus Jan 1's offset from the week
  # start, in whole weeks.
  defp week_of(d, start_dow) do
    {:ok, jan1} = Date.new(d.year, 1, 1)
    offset = Integer.mod(Date.day_of_week(jan1) - start_dow, 7)
    div(Date.day_of_year(d) - 1 + offset, 7) + 1
  end
end
