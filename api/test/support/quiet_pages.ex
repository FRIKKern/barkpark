defmodule BarkparkWeb.QuietPages do
  @moduledoc """
  For tests that drive a browser: when a page can be left.

  Leaving a page ends the reads of its lists, and one ended in the middle of a
  query takes the test's database connection with it: every page after it is
  refused. So a page is left when none of the open pages reads, twice in a row.

  This hides no fault: a page that reads on ends the test red.
  """

  import ExUnit.Assertions

  alias Phoenix.LiveView.Debug

  @doc "Waits until no open page reads. Red after some 10 seconds."
  def wait do
    still? = fn ->
      Process.sleep(50)
      not Enum.any?(Debug.list_liveviews(), &reads?(&1.pid))
    end

    assert Enum.any?(1..200, fn _ -> still?.() and still?.() end), "a page reads on"
    :ok
  end

  # The page handles what it was sent first. A read is a task it started, or one
  # the desk has set a timer for (`Desk.LiveRefresh`, up to two seconds after a
  # save). A page that lives and does not answer is busy.
  defp reads?(page) do
    case Debug.socket(page) do
      {:ok, %{assigns: assigns}} ->
        assigns[:refresh_timer] != nil or assigns[:desk_tasks_refresh] != nil or task?(page)

      {:error, _} ->
        Process.alive?(page)
    end
  end

  defp task?(page) do
    case Process.info(page, :links) do
      {:links, links} -> Enum.any?(links, &(is_pid(&1) and started_by?(&1, page)))
      nil -> false
    end
  end

  defp started_by?(pid, page) do
    with {:dictionary, dictionary} <- Process.info(pid, :dictionary),
         {_, ancestors} <- List.keyfind(dictionary, :"$ancestors", 0) do
      page in ancestors
    else
      _ -> false
    end
  end
end
