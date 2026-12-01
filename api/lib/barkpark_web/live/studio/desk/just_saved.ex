defmodule BarkparkWeb.Studio.Desk.JustSaved do
  @moduledoc """
  The footer says "Saved" for about 3 s after this tab's own save lands,
  then "Edited N ago" (task-6b336810643b1a70), as TanStack's DocumentPane
  (`justSaved`, J04) and Sanity's do.

  A save landed when the write says so (`:editor_write_landed`, set by
  `Shared`'s write path, reset when the next write starts) with
  "Saved" as its status. Each landed save is named by the row it wrote,
  `{doc_id, rev}`, and is seen once, so the events after it (another
  editor's frame, a hover) do not start the window again.

  The window holds only while the editor shows that row
  (`Desk.DocFooter.status/2`): another document opened, a Discard, a Publish
  or a reload is another row, and says what it says. The timer's message
  ends the window for its own row only, so a later save keeps its 3 s.
  """

  import Phoenix.Component, only: [assign: 3]

  @window_ms 3_000

  @doc "Starts the window when a save of this tab's has just landed."
  def follow(socket) do
    a = socket.assigns

    with true <- a[:editor_write_landed] == true and a[:save_status] == "Saved",
         %{doc_id: id, rev: rev} when is_binary(id) and is_binary(rev) <- a[:editor_doc],
         false <- a[:desk_saved_seen] == {id, rev} do
      Process.send_after(self(), {:desk_saved_over, {id, rev}}, @window_ms)

      socket
      |> assign(:desk_saved_seen, {id, rev})
      |> assign(:desk_just_saved, {id, rev})
    else
      _ -> socket
    end
  end

  @doc "The timer's message: the window of that save is over."
  def over(socket, row) do
    if socket.assigns[:desk_just_saved] == row,
      do: assign(socket, :desk_just_saved, nil),
      else: socket
  end

  @doc "Whether the footer is inside the window of the row the editor shows."
  def now?(assigns) do
    case {assigns[:desk_just_saved], assigns[:editor_doc]} do
      {{id, rev}, %{doc_id: id, rev: rev}} -> true
      _ -> false
    end
  end
end
