defmodule BarkparkWeb.Studio.Desk.RowWindow do
  @moduledoc """
  A long desk list draws only the rows near the view, as the TanStack
  Studio's (barkpark-studio app/src/components/Structure.tsx, `RowWindow`):
  a list longer than 150 rows draws a window of them between two spacers
  that keep the scroll height. A first page (100 rows) draws all.

  The window is the pane's state, like its `limit`. The browser
  (`bp-desk-row-window.js`) says which rows are in view (`rows-window`, with
  the measured row pitch); the window is those rows and 60 more past each
  edge. TanStack draws 30, in the same frame as the scroll; this window lands
  a round trip after it, and with 30 a scroll of a screen a frame (the spec's
  3,000 px steps) ran past rows that were never drawn. A read that lands (a live insert, a sort, the rest of the list) keeps
  the window, so the rows in view stay drawn and the scroll stays where it
  was; a window past the end of a shorter list moves back inside it.

  Row ids and `aria-posinset` count from the list's top, drawn or not, and a
  windowed row says the list's size (`aria-setsize`). The selection is the
  server's (`Desk.Bulk`), so a tick or a Shift-range reaches rows not drawn.
  A list search's hits (at most a page) are never windowed, so its lit row is
  always drawn.
  """

  import Phoenix.Component, only: [assign: 3, assign_new: 3]

  @from 150
  @overscan 60
  @start 2 * @overscan
  # The most rows a view may ask for; past it the window is cut at its top.
  @most_in_view 300
  # A row's height with its gap, until the browser has measured one.
  @pitch 49.0

  @typedoc "What a windowed list draws: rows `first` up to `stop` (not drawn) of `n`."
  @type t :: %{n: pos_integer(), first: non_neg_integer(), stop: pos_integer(), pitch: float()}

  @doc "A list's starting window: the first rows."
  @spec init(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def init(socket) do
    socket
    |> assign_new(:row_window, fn -> {0, @start} end)
    |> assign_new(:row_pitch, fn -> @pitch end)
  end

  @doc """
  The window a pane draws now, or nil when it draws every row: not a list, no
  rows read, or no more than #{@from} of them.
  """
  @spec drawn(map()) :: t() | nil
  def drawn(%{pane: %{kind: :list}, data: %{ok?: true, result: %{entries: entries}}} = assigns) do
    n = length(entries)
    if n > @from, do: clamp(n, Map.get(assigns, :row_window, {0, @start}), assigns)
  end

  def drawn(_assigns), do: nil

  # A window ends at the list's end, and holds at least the first window's
  # rows: one past a list that shrank moves back inside it.
  defp clamp(n, {first, stop}, assigns) do
    stop = min(stop, n)
    first = first |> min(stop - @start) |> max(0)
    %{n: n, first: first, stop: stop, pitch: Map.get(assigns, :row_pitch, @pitch)}
  end

  @doc """
  The height of the spacer before the window's rows, and after them. A window
  from the first row has none before (`before?/1`): a spacer put in front of
  the rows would move them all.
  """
  @spec spacers(t()) :: {String.t(), String.t()}
  def spacers(%{n: n, first: first, stop: stop, pitch: pitch}),
    do: {height(first * pitch), height((n - stop) * pitch)}

  @doc "Whether rows above the window are not drawn: only then is there a spacer before it."
  @spec before?(t() | nil) :: boolean()
  def before?(%{first: first}), do: first > 0
  def before?(_none), do: false

  defp height(px), do: "height: #{:erlang.float_to_binary(px * 1.0, decimals: 2)}px"

  @doc """
  The list grew from `held` rows to more (the scroll reached its end, or a
  keyboard walk did): the window keeps every row it drew and 60 more, so the
  patch only adds rows. A row the patch dropped above the one with focus would
  move it in the DOM (morphdom moves each kept row past a dropped one), and a
  moved row loses the focus, and with it the steps a held ArrowDown owes.
  """
  @spec grown(Phoenix.LiveView.Socket.t(), non_neg_integer()) :: Phoenix.LiveView.Socket.t()
  def grown(socket, held) when held <= @from,
    do: assign(socket, :row_window, {0, held + @overscan})

  def grown(socket, _held), do: socket

  @doc """
  The browser's `rows-window`: rows `first` to `last` (0-based, both drawn)
  are in view, and a row with its gap is `pitch` pixels high. A payload that
  is not that is ignored.
  """
  @spec move(Phoenix.LiveView.Socket.t(), map()) :: Phoenix.LiveView.Socket.t()
  def move(socket, %{"first" => first, "last" => last} = params)
      when is_integer(first) and is_integer(last) and first >= 0 and last >= first do
    first = max(first, last - @most_in_view)

    socket
    |> assign(:row_window, {max(first - @overscan, 0), last + 1 + @overscan})
    |> assign(:row_pitch, pitch(params["pitch"], socket.assigns[:row_pitch] || @pitch))
  end

  def move(socket, _params), do: socket

  defp pitch(px, _held) when is_number(px) and px >= 8 and px <= 400, do: px * 1.0
  defp pitch(_px, held), do: held
end
