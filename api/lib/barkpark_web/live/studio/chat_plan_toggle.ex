defmodule BarkparkWeb.Studio.ChatPlanToggle do
  @moduledoc """
  The chat tab's "Show full plan" / "Show less" toggle.

  The button sends the plan message id as a string. `String.to_integer/1`
  raised on a stale or odd id and took the chat view down, so `toggle/2`
  parses the id and leaves the set as it was when the id is not a whole
  number.
  """

  @doc """
  Flip the plan message `id` (a string from `phx-value-id`) in the `expanded`
  set. An id that is not a whole number leaves the set unchanged.
  """
  @spec toggle(MapSet.t(), term()) :: MapSet.t()
  def toggle(expanded, id) when is_binary(id) do
    case Integer.parse(id) do
      {n, ""} -> flip(expanded, n)
      _ -> expanded
    end
  end

  def toggle(expanded, _id), do: expanded

  defp flip(expanded, n) do
    if MapSet.member?(expanded, n), do: MapSet.delete(expanded, n), else: MapSet.put(expanded, n)
  end
end
