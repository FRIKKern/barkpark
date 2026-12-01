defmodule BarkparkWeb.Studio.StudioLive.Handlers.ShiftedRows do
  @moduledoc """
  A list of rows that names no one row (`PlainRowText`) that another
  editor's save shifted while A's form was dirty in it, held whole on A's
  autosave (task-01c8574be60eee39).

  Such rows pair by index. B's save that put a row in front of them (or
  took one out) and edited the row it pushed down raises the banner, and
  A's form keeps A's list (`Lifecycle.keep_unsaved_fields/2`). A's next
  post wrote A's list over B's: its row count, and each row by index, so
  B's edit and B's row were gone. A note by index cannot hold it: the
  index names another row on each side (`RemoteValues.note_rows/4`).

  `mark/5` records each such list when B's frame lands: the store's list
  is shifted from the base (`PlainRowText.aligned/4`, read only) and A's
  form kept its own. While the banner shows, `split/2` leaves the list out
  of A's autosave, so the store keeps the list as it holds it then, B's
  later saves included, and `hold/3` keeps A's list in the form, unsaved,
  under the banner, its autosave paused. An explicit Save writes A's list,
  as it writes every field the banner names; a Save or Reload ends the
  banner, and the next frame starts the record again.
  """

  import Phoenix.Component, only: [assign: 3]

  alias BarkparkWeb.Studio.StudioLive.Handlers.PlainRowText
  alias BarkparkWeb.Studio.StudioLive.Handlers.TextUnderLock

  @doc """
  After B's frame: the lists in `keys` (A's unsaved fields) that name no
  one row, that `theirs` shifted from `base`, and whose value in `form`
  (A's form after the frame) is not theirs. Kept with those recorded
  before while the banner showed.
  """
  def mark(socket, keys, base, theirs, form) do
    before =
      if socket.assigns[:doc_conflict] == true,
        do: socket.assigns[:editor_rows_shifted] || MapSet.new(),
        else: MapSet.new()

    shifted =
      for key <- keys,
          plain?(Map.get(base, key)) or plain?(Map.get(theirs, key)) or plain?(Map.get(form, key)),
          shifted?(base, theirs, key),
          into: MapSet.new(),
          do: key

    marks =
      for key <- MapSet.union(before, shifted),
          Map.get(form, key) != Map.get(theirs, key),
          into: MapSet.new(),
          do: key

    assign(socket, :editor_rows_shifted, marks)
  end

  @doc """
  `{doc, held}`: the autosave's post without each recorded list it carries
  while the banner names it, and those lists' keys. The save keeps a stored
  field the post does not carry (`Content.Forms`).
  """
  def split(socket, doc) when is_map(doc) do
    a = socket.assigns

    held =
      for key <- a[:editor_rows_shifted] || MapSet.new(),
          named?(a, key) and Map.has_key?(doc, key),
          do: key

    {Map.drop(doc, held), held}
  end

  @doc """
  A's list for each key in `held`, as `sent` posted it, back in the form
  with the banner, and its autosave named paused.
  """
  def hold(socket, [], _sent), do: socket

  def hold(socket, held, sent) do
    socket
    |> TextUnderLock.hold(held, sent)
    |> assign(:editor_text_paused, Enum.uniq((socket.assigns[:editor_text_paused] || []) ++ held))
  end

  # A mark counts while the banner names its list (no names: the whole
  # document), as `TextRejoin` reads it: a Save or Reload ended that
  # banner, and a later one raised for another field is not its.
  defp named?(a, key) do
    fields = a[:editor_clash_fields] || []
    a[:doc_conflict] == true and (fields == [] or key in fields)
  end

  # B put a row in front of the list or took one out: a row before the end
  # of the shorter list sits at another index (`PlainRowText.aligned/4`).
  defp shifted?(base, theirs, key) do
    b = Map.get(base, key)
    t = Map.get(theirs, key)

    is_list(b) and is_list(t) and
      PlainRowText.aligned(base, theirs, base, key) < min(length(b), length(t))
  end

  # A row with no `_key` (or `""`), or one another row of the list has too.
  defp plain?(rows) when is_list(rows) do
    keys = for %{"_key" => k} when is_binary(k) and k != "" <- rows, do: k
    freq = Enum.frequencies(keys)

    Enum.any?(rows, fn
      %{"_key" => k} when is_binary(k) and k != "" -> freq[k] > 1
      %{} -> true
      _ -> false
    end)
  end

  defp plain?(_rows), do: false
end
