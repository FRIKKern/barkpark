defmodule BarkparkWeb.Studio.StudioLive.Handlers.RowConfirmed do
  @moduledoc """
  The `ok` digest (`TextConfirmed`) of a keyed row's string, bound to its
  row (task-cdaec859d77b6f38, task-56414a7170c86c14).

  A row string's input is named by its index (`doc[rows][1].note`), and B
  can put a row in front of A's or take one out. The rejoin rule then finds
  A's row in the store by its `_key` (`TextRejoin`), and asked what the page
  drew there by the number this socket sent it at birth
  (`RemoteValues.row_drew/3`). Two things that number cannot say:

    * after a rejoin, the old socket's number means nothing to the new
      one, so a post in A's row was held when B only put a row in front;
    * on a live socket, A's own autosave in the row never moves it, so once
      A had autosaved there, B putting a row in front or taking one out
      held A's next post, until a Save.

  So a row string carries an `ok` digest, as other strings do: drawn with
  the form (`drawn/2`), sent with the birth push (`oks/2`), and confirmed
  after a post the store holds as posted (`confirm/4`). The digest hashes
  the row's `_key` and the subfield with the value. The page keeps it under
  the input's name, by index, and a later draw can give that name to
  another row; a digest made for one row can never match another's.

  `known/5` reads it for a post in a row the store holds elsewhere: the
  page's digest is the stored string's, `:same`; it is another's (B wrote
  A's row, also back to a value the page was shown before: the digest is
  of the newest value confirmed), `:other`; the page holds none for that
  input, `:none`, and the number decides as before.
  """

  import Phoenix.LiveView, only: [push_event: 3]

  alias BarkparkWeb.Studio.StudioLive.Handlers.RemoteValues
  alias BarkparkWeb.Studio.StudioLive.Handlers.TextConfirmed

  @event "bp:form-confirmed"

  @doc "The digest of `value`, the string `sub` of the row with `_key` `k`."
  def digest(k, sub, value) when is_binary(k) and is_binary(sub) and is_binary(value),
    do: TextConfirmed.digest(Enum.join(["row", k, sub, value], <<0>>))

  @doc "Per input name, the digest of each keyed row string `form` draws."
  def drawn(schema, form) when is_map(form),
    do: oks(form, RemoteValues.row_units(schema, form))

  def drawn(_schema, _form), do: %{}

  @doc "Per input name, the digest of each row string at `paths` in `form`."
  def oks(form, paths) do
    for [key, i, sub] = path <- paths,
        k = row_key(form, key, i),
        value = RemoteValues.value_at(form, path),
        is_binary(k) and is_binary(value),
        into: %{},
        do: {RemoteValues.input_name(path), digest(k, sub, value)}
  end

  @doc """
  What the post (`seen`, the raw `_bp_seen`) says the page was confirmed at
  `posted` (the row string's path as posted), for the row with `_key` `k`
  whose string the store holds as `stored`: `:same`, `:other` or `:none`.
  """
  def known(seen, [_key, _i, sub] = posted, k, stored)
      when is_binary(seen) and is_binary(k) and is_binary(sub) do
    case Map.get(seen_oks(seen), RemoteValues.input_name(posted)) do
      ok when is_binary(ok) ->
        if is_binary(stored) and ok == digest(k, sub, stored), do: :same, else: :other

      _ ->
        :none
    end
  end

  def known(_seen, _posted, _k, _stored), do: :none

  @doc """
  After the write: each row string of the post (`rows`, `TextRejoin.rows/3`'s
  `{at, posted}`, `at` its path in `sent`) the store now holds as posted, in
  the row of the same `_key`, is confirmed to the page under its posted
  name. One the page already holds that digest for is not sent again.

  `sent` is the folded post as the page sent it, before `TextRejoin.split`
  put each held row string back to the store's value: a held string is
  never confirmed, nor any value the page did not send (#29501 r1 review:
  confirming the put-back value let a second rejoin read B's string as
  one the page was shown, and A's words went over it with no banner).
  """
  def confirm(socket, rows, sent, seen) when is_list(rows) and is_map(sent) do
    content =
      case socket.assigns[:editor_doc] do
        %{content: %{} = content} -> content
        _ -> %{}
      end

    held = seen_oks(seen)

    oks =
      for {[key, j, sub] = at, posted} <- rows,
          k = row_key(sent, key, j),
          mine = RemoteValues.value_at(sent, at),
          is_binary(k) and is_binary(mine),
          stored_sub(content, key, k, sub) == mine,
          name = RemoteValues.input_name(posted),
          ok = digest(k, sub, mine),
          Map.get(held, name) != ok,
          into: %{},
          do: {name, ok}

    if oks == %{}, do: socket, else: push_event(socket, @event, %{oks: oks})
  end

  def confirm(socket, _rows, _doc, _seen), do: socket

  # The string `sub` of the one row with `_key` `k`: none when the store
  # holds that `_key` twice.
  defp stored_sub(content, key, k, sub) do
    with rows when is_list(rows) <- Map.get(content, key),
         [%{} = row] <- Enum.filter(rows, &match?(%{"_key" => ^k}, &1)),
         do: Map.get(row, sub),
         else: (_ -> :none)
  end

  defp row_key(form, key, i) do
    case Map.get(form, key) do
      rows when is_list(rows) ->
        case Enum.at(rows, i) do
          %{"_key" => k} when is_binary(k) and k != "" -> k
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp seen_oks(seen) when is_binary(seen) do
    case Jason.decode(seen) do
      {:ok, %{"ok" => %{} = oks}} -> oks
      _ -> %{}
    end
  end

  defp seen_oks(_seen), do: %{}
end
