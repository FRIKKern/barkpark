defmodule BarkparkWeb.Studio.StudioLive.Handlers.RowAt do
  @moduledoc """
  Whether a post of a keyless row was sent before the page redrew the row
  A removed (task-a9d2941b9310bf0b, #29349 review, T5).

  A keyless row has only its index. After A removes keyless P, a post the
  page sent before it redrew still carries P under P's index, and the fold
  drops it: that is A's own removal, not a loss (`DroppedRows`). A post
  sent after the redraw carries Q, the row that moved up, and when another
  editor removed Q, A's words there are a loss. The rich text owner entry
  could not tell them apart when P and Q draw the same rich text (empty,
  the usual state of a row nobody wrote in), and no remount comes then
  (`RowMounts`).

  So each keyless row's place carries a count, drawn into a hidden input
  outside the editor wrappers (`_bp_row_at[]`, `"doc[rows][0]|n"`), which
  the page's patch keeps current. It goes up for each index where A's side
  put another row: at the same door as `RowMounts.replaced/2` (an array
  op, an undo or redo, a paste, a revert, a restore), and at A's removal
  itself (`mark/3`), so two rows that hold the same values count too. A
  removal is marked with the count before it: a post naming that count
  or less is from before the redraw. A row the form holds again (an undo)
  ends its mark. A post with no count for the row (a page drawn before
  this) is read as before: shown.

  The counts ride `editor_row_mounts` under `{:at, path}` keys, so they
  reach every row the remount counts reach. They are not sent at a join
  (`RowMounts.attr/1` sends the remount counts only): a new socket has no
  marks to read them against.
  """

  import Phoenix.Component, only: [assign: 2]

  alias BarkparkWeb.Studio.StudioLive.Handlers.RichTextRemote

  @max_entries 500
  @max_bytes 600
  @max_count 100_000

  @doc "The count of the row at input path `prefix` (`doc[rows][0]`), with its outer rows'."
  def count(mounts, prefix) when is_map(mounts) and is_binary(prefix) do
    ~r/\[\d+\]/
    |> Regex.scan(prefix, return: :index)
    |> Enum.map(fn [{at, len}] -> Map.get(mounts, {:at, binary_part(prefix, 0, at + len)}, 0) end)
    |> Enum.sum()
  end

  def count(_mounts, _prefix), do: 0

  @doc "The hidden input's value for the row at `prefix`."
  def value(mounts, prefix), do: "#{prefix}|#{count(mounts, prefix)}"

  @doc """
  After A's side put a form the server built in place of `old_form`: each
  row whose value at its index changed counts one more, and a row A
  removed that the form holds again is no longer A's removal.
  """
  def replaced(socket, old_form) do
    new_form = socket.assigns[:editor_form]

    if is_map(old_form) and is_map(new_form) and old_form != new_form do
      socket
      |> bump(changed(old_form, new_form, [], []))
      |> back(new_form)
    else
      socket
    end
  end

  @doc """
  A keyless row A removed (`row`, the form's row at `path`): marked with
  its place's count before the removal, and that place counts one more.
  """
  def mark(socket, row, path) do
    prefix = RichTextRemote.input_name(path)
    n = count(socket.assigns[:editor_row_mounts] || %{}, prefix)
    marks = socket.assigns[:editor_rt_removed] || MapSet.new()

    socket
    |> assign(editor_rt_removed: MapSet.put(marks, {:keyless, prefix, n, path, digest(row)}))
    |> bump([prefix])
  end

  @doc """
  The row prefixes whose posted count (`params["_bp_row_at"]`) is at or
  below a mark of A's removal there: the post is from before the redraw.
  """
  def stale(socket, params) do
    posted = posted(params)

    for {:keyless, prefix, n, _path, _digest} <-
          socket.assigns[:editor_rt_removed] || MapSet.new(),
        is_integer(Map.get(posted, prefix)),
        Map.fetch!(posted, prefix) <= n,
        into: MapSet.new(),
        do: prefix
  end

  @doc """
  The counts a post carries, by row prefix. Bounded: it comes from the
  page. A list over `#{@max_entries}` entries, or any entry that is not
  valid UTF-8 `doc[…]|n`, gives none. A prefix named twice is read at its
  lowest count, so a post cannot raise a count past A's mark.
  """
  def posted(%{"_bp_row_at" => entries})
      when is_list(entries) and length(entries) <= @max_entries do
    Enum.reduce_while(entries, %{}, fn entry, acc ->
      case entry(entry) do
        {prefix, n} -> {:cont, Map.update(acc, prefix, n, &min(&1, n))}
        nil -> {:halt, %{}}
      end
    end)
  end

  def posted(_params), do: %{}

  defp entry(entry) when is_binary(entry) and byte_size(entry) <= @max_bytes do
    with true <- String.valid?(entry),
         [prefix, digits] <-
           Regex.run(~r/\A(doc\[[^|]*)\|(\d{1,6})\z/, entry, capture: :all_but_first),
         n when n <= @max_count <- String.to_integer(digits) do
      {prefix, n}
    else
      _ -> nil
    end
  end

  defp entry(_entry), do: nil

  defp bump(socket, []), do: socket

  defp bump(socket, prefixes) do
    mounts =
      Enum.reduce(prefixes, socket.assigns[:editor_row_mounts] || %{}, fn prefix, acc ->
        Map.update(acc, {:at, prefix}, 1, &min(&1 + 1, @max_count))
      end)

    assign(socket, editor_row_mounts: mounts)
  end

  defp back(socket, form) do
    marks = socket.assigns[:editor_rt_removed] || MapSet.new()

    again =
      for {:keyless, _prefix, _n, path, digest} = mark <- marks,
          digest(get(form, path)) == digest,
          do: mark

    if again == [],
      do: socket,
      else: assign(socket, editor_rt_removed: MapSet.difference(marks, MapSet.new(again)))
  end

  # The input prefixes of each object in a list whose value at its index
  # differs between the two forms, inner rows of a changed row too. A rich
  # text's blocks are values, not rows.
  defp changed(old, new, path, acc) when is_map(new) do
    Enum.reduce(new, acc, fn
      {key, value}, acc when is_binary(key) and (is_map(value) or is_list(value)) ->
        changed(if(is_map(old), do: Map.get(old, key)), value, path ++ [key], acc)

      _, acc ->
        acc
    end)
  end

  defp changed(old, new, path, acc) when is_list(new) and path != [] do
    old = if is_list(old), do: old, else: []

    if Enum.all?(new, &block?/1) do
      acc
    else
      # Walked beside the old list, not `Enum.at/2` per row: one pass on a
      # long list (#29396 review; 5000 rows took 59 ms for one edit).
      new
      |> Enum.with_index()
      |> Enum.reduce({old, acc}, fn
        {%{} = row, i}, {old, acc} ->
          {was, rest} = next(old)

          if was == row,
            do: {rest, acc},
            else:
              {rest,
               changed(was, row, path ++ [i], [RichTextRemote.input_name(path ++ [i]) | acc])}

        _, {old, acc} ->
          {elem(next(old), 1), acc}
      end)
      |> elem(1)
    end
  end

  defp changed(_old, _new, _path, acc), do: acc

  defp next([was | rest]), do: {was, rest}
  defp next([]), do: {nil, []}

  defp block?(%{"_type" => type}) when type in ["block", "span"], do: true
  defp block?(%{"children" => _}), do: true
  defp block?(_value), do: false

  # A row by what it draws: its rich text as drawn (keys aside), the rest as is.
  defp digest(%{} = row) do
    row
    |> Map.delete("_key")
    |> Map.new(fn
      {k, v} when is_list(v) ->
        {k, if(Enum.all?(v, &block?/1), do: RichTextRemote.drawn(v), else: v)}

      {k, v} ->
        {k, v}
    end)
    |> :erlang.phash2()
  end

  defp digest(_row), do: nil

  defp get(form, path) do
    Enum.reduce_while(path, form, fn
      seg, %{} = m when is_binary(seg) -> {:cont, Map.get(m, seg)}
      i, l when is_integer(i) and is_list(l) -> {:cont, Enum.at(l, i)}
      _, _ -> {:halt, nil}
    end)
  end
end
