defmodule Barkpark.Plugins.Sheets.Weeks do
  @moduledoc """
  WEEKDAY, WEEKNUM and ISOWEEKNUM return types, kept out of the engine.

  WEEKDAY: 1 (default) Sun=1..Sat=7, 2 Mon=1..Sun=7, 3 Mon=0..Sun=6, and
  Excel's 11..17, where day 1 is Monday (11) through Sunday (17).
  WEEKNUM: 1 (default) weeks start Sunday, 2 Monday, 11..17 Monday through
  Sunday (system 1: week 1 holds Jan 1), and 21 the ISO week, which is
  ISOWEEKNUM. A type off these lists is #NUM!. The type truncates first.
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

  @doc "The weekday number of `d` for WEEKDAY's `type`, or #NUM!."
  @spec weekday(Date.t(), number()) :: integer() | {:error, String.t()}
  def weekday(d, type) do
    case trunc(type) do
      1 -> day_from(d, 7)
      2 -> day_from(d, 1)
      3 -> day_from(d, 1) - 1
      t when t in 11..17 -> day_from(d, t - 10)
      _ -> {:error, "#NUM!"}
    end
  end

  @doc "The week number of `d` for WEEKNUM's `type`, or #NUM!."
  @spec weeknum(Date.t(), number()) :: integer() | {:error, String.t()}
  def weeknum(d, type) do
    case trunc(type) do
      1 -> week_of(d, 7)
      2 -> week_of(d, 1)
      t when t in 11..17 -> week_of(d, t - 10)
      21 -> isoweeknum(d)
      _ -> {:error, "#NUM!"}
    end
  end

  @doc "The ISO 8601 week number of `d` (1..53)."
  @spec isoweeknum(Date.t()) :: pos_integer()
  def isoweeknum(d) do
    {_iso_year, week} = :calendar.iso_week_number({d.year, d.month, d.day})
    week
  end

  # 1..7, counting `start_dow` (Date.day_of_week numbering: 1 = Monday,
  # 7 = Sunday) as day 1.
  defp day_from(d, start_dow), do: Integer.mod(Date.day_of_week(d) - start_dow, 7) + 1

  # System-1 week number: days into the year plus Jan 1's offset from the
  # week's first day.
  defp week_of(d, start_dow) do
    {:ok, jan1} = Date.new(d.year, 1, 1)
    div(Date.day_of_year(d) - 1 + day_from(jan1, start_dow) - 1, 7) + 1
  end
end
