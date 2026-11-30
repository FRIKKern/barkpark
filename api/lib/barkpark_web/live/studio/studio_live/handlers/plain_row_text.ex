defmodule BarkparkWeb.Studio.StudioLive.Handlers.PlainRowText do
  @moduledoc """
  A free-text string of a row that has no `_key`, or a `_key` another row of
  its list has too, read by a rejoin (task-42658760bbb1641b).

  `TextRejoin` finds a keyed row's string in the store by the row's `_key`
  (`RemoteValues.row_units/2`). These rows name no one row, so they were not
  read at all: after a rejoin, A's post into one was written over B's newer
  words with no banner. Nothing tells A's row from B's here, so the string
  is read by its index, and only what the page was shown there decides:

    * `born/1` numbers it, as it numbers every string it reads
      (`RemoteValues.born/1`);
    * its `ok` digest (`TextConfirmed`) is bound to the subfield and the
      value (`digest/2`), drawn with the form (`drawn/2`), sent with the
      birth push (`oks/2`) and confirmed after a post the store holds as
      posted (`confirm/4`);
    * on a rejoin, a post the page typed on a value this socket never sent
      (`RemoteValues.born_untaken?/3`) is held unless the page's digest is
      the stored string's (`untaken?/4`): B swapped, replaced or wrote the
      row while the page was away;
    * on a live socket, B's save that changes it is pushed and numbered
      (`RemoteValues.push_rows/3`, or remembered under A's kept words on a
      dirty form, `note_rows/4`), and a post still numbered from before is
      held (`RemoteValues.row_lagging?/4`, task-f05ca7af500ceee6).

  The digest of one family never matches another's: a keyed row's
  (`RowConfirmed.digest/3`) or a top-level string's.
  """

  import Phoenix.LiveView, only: [push_event: 3]

  alias BarkparkWeb.Studio.StudioLive.Handlers.RemoteValues
  alias BarkparkWeb.Studio.StudioLive.Handlers.TextConfirmed

  @event "bp:form-confirmed"

  @doc """
  Each free-text string of a row of an `arrayOf` field whose members are
  `composite`, where the row has no `_key` (or `""`) or one another row of
  the list has too: `[key, index, sub]`, the input `doc[key][index].sub`.
  """
  def units(%{fields: fields}, form) when is_list(fields) and is_map(form) do
    for %{"name" => key, "type" => "arrayOf", "of" => of} when is_binary(key) <- fields,
        rows when is_list(rows) <- [Map.get(form, key)],
        keys = Enum.frequencies(for %{"_key" => k} <- rows, do: k),
        {%{} = row, i} <- Enum.with_index(rows),
        plain?(row, keys),
        %{"fields" => subs} when is_list(subs) <- [member(of, row)],
        {sub, value} <- row,
        is_binary(sub) and is_binary(value),
        text?(subs, sub),
        do: [key, i, sub]
  end

  def units(_schema, _form), do: []

  defp plain?(%{"_key" => k}, keys) when is_binary(k) and k != "", do: keys[k] > 1
  defp plain?(_row, _keys), do: true

  # The row's member type, by its `_type` (the one member when it names none).
  defp member(of, row) do
    of = if is_list(of), do: of, else: [of]
    type = Map.get(row, "_type")

    Enum.find(of, fn m ->
      is_map(m) and m["type"] == "composite" and
        (m["name"] == type or (is_nil(type) and length(of) == 1))
    end)
  end

  defp text?(subs, sub),
    do:
      Enum.any?(subs, &(is_map(&1) and &1["name"] == sub)) and
        RemoteValues.free_text?(%{fields: subs}, sub)

  @doc """
  How many rows at the head of the list at `key` sit at the same index in
  `base`, `theirs` and `form` (task-8527909c476dd3ef). A side with as many
  rows as `base` shifts none. One that added or dropped rows did so at one
  place (`shift_at/2`): rows before it stay where they were, rows from it on
  are paired by index with another row on some side, so B's change there is
  noted nowhere (task-f8b0e61c798e9f49).
  """
  def aligned(base, theirs, form, key) do
    rows = List.wrap(Map.get(base, key))

    min(
      shift_at(rows, List.wrap(Map.get(theirs, key))),
      shift_at(rows, List.wrap(Map.get(form, key)))
    )
  end

  # Where `side` added or dropped its rows: the place `p` that leaves the
  # fewest rows changed when its rows before `p` are paired with the base's
  # by index and those after the added (or dropped) rows by index from
  # there (task-83c93b7f1abd27eb). A row put in front and the row it pushed
  # down edited in one save is a shift at 0, not an edit of r0. When two
  # places change as many rows, nothing says which one it was: the first,
  # as rows before it sit at the same index under each, and none from it on
  # is noted against another row. A's page still shows the clash banner for
  # B's frame.
  defp shift_at(base, side) when length(base) == length(side), do: length(side)

  defp shift_at(base, side) do
    {long, short} = if length(side) > length(base), do: {side, base}, else: {base, side}
    d = length(long) - length(short)

    costs =
      for p <- 0..length(short) do
        {before, rest} = Enum.split(short, p)
        {p, changed(before, long) + changed(rest, Enum.drop(long, p + d))}
      end

    least = costs |> Enum.map(&elem(&1, 1)) |> Enum.min()

    # The smallest place of those tied.
    hd(for {p, ^least} <- costs, do: p)
  end

  defp changed(rows, others),
    do: rows |> Enum.zip(others) |> Enum.count(fn {a, b} -> a != b end)

  @doc "The digest of `value`, the string `sub` of a row that names no one row."
  def digest(sub, value) when is_binary(sub) and is_binary(value),
    do: TextConfirmed.digest(Enum.join(["plain", sub, value], <<0>>))

  @doc "Per input name, the digest of each such string `form` draws."
  def drawn(schema, form) when is_map(form), do: oks(form, units(schema, form))
  def drawn(_schema, _form), do: %{}

  @doc "Per input name, the digest of each string at `paths` in `form`."
  def oks(form, paths) do
    for [_key, _i, sub] = path <- paths,
        value = RemoteValues.value_at(form, path),
        is_binary(value),
        into: %{},
        do: {RemoteValues.input_name(path), digest(sub, value)}
  end

  @doc """
  Whether a rejoin's post at `path` (`seen`, the raw `_bp_seen`) was typed
  on another value than `stored`, the store's string at that index: the
  page reports a number this socket never sent there, and its digest is
  not the stored string's.
  """
  def untaken?(socket, seen, [_key, _i, sub] = path, stored) when is_binary(stored) do
    RemoteValues.row_lagging?(socket, path, seen, stored) or
      (RemoteValues.born_untaken?(socket, path, seen) and
         Map.get(seen_oks(seen), RemoteValues.input_name(path)) != digest(sub, stored))
  end

  def untaken?(_socket, _seen, _path, _stored), do: false

  @doc """
  After the write: each string at `paths` the page sent (`sent`, the folded
  post before `TextRejoin.split` put a held string back) that the store now
  holds as sent at that index is confirmed to the page. A held string is
  never confirmed (#29501 r1 review).
  """
  def confirm(socket, paths, sent, seen) when is_list(paths) and is_map(sent) do
    content =
      case socket.assigns[:editor_doc] do
        %{content: %{} = content} -> content
        _ -> %{}
      end

    held = seen_oks(seen)

    oks =
      for [_key, _i, sub] = path <- paths,
          mine = RemoteValues.value_at(sent, path),
          is_binary(mine),
          RemoteValues.value_at(content, path) == mine,
          name = RemoteValues.input_name(path),
          ok = digest(sub, mine),
          Map.get(held, name) != ok,
          into: %{},
          do: {name, ok}

    if oks == %{}, do: socket, else: push_event(socket, @event, %{oks: oks})
  end

  def confirm(socket, _paths, _sent, _seen), do: socket

  defp seen_oks(seen) when is_binary(seen) do
    case Jason.decode(seen) do
      {:ok, %{"ok" => %{} = oks}} -> oks
      _ -> %{}
    end
  end

  defp seen_oks(_seen), do: %{}
end
