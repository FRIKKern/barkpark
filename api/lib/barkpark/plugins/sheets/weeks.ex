defmodule Barkpark.Plugins.Sheets.Weeks do
  @moduledoc """
  Excel's return types for WEEKDAY and WEEKNUM, and ISOWEEKNUM, kept out of the engine.

  A type names the day a week starts on. WEEKDAY: 1 Sun=1..Sat=7 (default),
  2 Mon=1..Sun=7, 3 Mon=0..Sun=6, and 11..17 count 1..7 from Monday (11)
  through Sunday (17). WEEKNUM: 1 weeks start Sunday (default), 2 Monday,
  11..17 Monday through Sunday (all system 1: week 1 holds Jan 1), and 21 the
  ISO week, which ISOWEEKNUM answers. Any other type is `nil`, which the engine
  answers as #NUM!.
  """

  @doc "Signature for ISOWEEKNUM, in the shape of `Engine.function_specs/0`."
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

  @doc "The day of the week of `d` under WEEKDAY's `type`; `nil` for an unknown type."
  @spec weekday(Date.t(), integer()) :: non_neg_integer() | nil
  def weekday(d, 3), do: Date.day_of_week(d) - 1

  def weekday(d, type) do
    case week_start(type) do
      nil -> nil
      start -> Integer.mod(Date.day_of_week(d) - start, 7) + 1
    end
  end

  @doc "The week number of `d` under WEEKNUM's `type`; `nil` for an unknown type."
  @spec weeknum(Date.t(), integer()) :: pos_integer() | nil
  def weeknum(d, 21) do
    {_iso_year, week} = :calendar.iso_week_number({d.year, d.month, d.day})
    week
  end

  def weeknum(d, type) do
    case week_start(type) do
      nil -> nil
      start -> week_of(d, start)
    end
  end

  # The day a type's week starts on, in Date.day_of_week numbering
  # (1 = Monday .. 7 = Sunday).
  defp week_start(1), do: 7
  defp week_start(2), do: 1
  defp week_start(type) when type in 11..17, do: type - 10
  defp week_start(_type), do: nil

  # System-1 week number: days into the year plus Jan 1's offset from the
  # week's start day.
  defp week_of(d, start) do
    {:ok, jan1} = Date.new(d.year, 1, 1)
    offset = Integer.mod(Date.day_of_week(jan1) - start, 7)
    div(Date.day_of_year(d) - 1 + offset, 7) + 1
  end
end
