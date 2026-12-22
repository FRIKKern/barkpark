defmodule BarkparkWeb.Studio.StudioLive.Handlers.RowMounts do
  @moduledoc """
  How many times another row came to sit under a row's place: the count its
  rich text editor's wrapper id carries (`CompositeField`, `bp-rt-sub-…`).

  The editor sits in a `phx-update="ignore"` wrapper. Its id named the
  input and the row's `_key`, so for keyless rows it was the same for any
  row at one index. After A removed keyless row P, the editor at index 0
  kept P's text, P's owner entry and P's input while Q moved up under it,
  and A's next edit in row 0, even only Q's note, wrote P's text over Q's
  (task-dd336795aff64006). A changed count changes the id, so the page
  remounts the editor and draws the row now there.

  The count goes up for each index whose rich text A's side replaced with
  a form the server built (`replaced/2`): an array op, an undo or redo, a
  paste, a revert, a restore. A row whose rich text did not change keeps
  its count and its mount, so the words A has not posted yet stay put.

  A new socket starts with no counts. The page sends its counts on each
  join with its form generation (`data-bp-row-mounts`, `RejoinForm`), so a
  rejoin draws the page's wrapper ids and the editors keep what was typed
  while the socket was down.
  """

  import Phoenix.Component, only: [assign: 2]

  alias BarkparkWeb.Studio.StudioLive.Handlers.LanguageRows
  alias BarkparkWeb.Studio.StudioLive.Handlers.RichTextRemote
  alias BarkparkWeb.Studio.StudioLive.Handlers.RowAt
  alias BarkparkWeb.Studio.StudioLive.Handlers.RichTextRemote.RowDraws

  @doc """
  The socket after A's side put a form the server built in place of
  `old_form`: an array op, an undo or redo, a paste, a revert, a restore,
  a Reload, a navigation back to the same document. Each row whose rich
  text the new form draws differs from what `old_form` draws at that index
  counts one more, so its editor draws the new value. A page's own post is
  not one of these: what it posted is what its editors show
  (`Fields.autosave/4`).
  Another editor's save is not either: its values reach the page's editors
  by the remote push (`RichTextRemote`).
  """
  def replaced(socket, old_form),
    do:
      socket
      |> remounts(old_form)
      |> languages(old_form, socket.assigns[:editor_form])
      |> RowAt.replaced(old_form)

  @doc """
  The socket after `new_form` took the place of `old_form` by another hand than
  the page's: each language of a formatted text in an object or a row whose text
  differs counts one more, and its editor is drawn anew. Another editor's save
  too: no script brings its texts to these editors (`LanguageRows`). Never called
  for what the page posted itself, landed or refused.
  """
  def languages(socket, old_form, new_form) when is_map(old_form) and is_map(new_form) do
    schema = socket.assigns[:editor_schema]
    bump(socket, LanguageRows.changed(schema, old_form, new_form, drawn(socket.assigns)))
  end

  def languages(socket, _old_form, _new_form), do: socket

  defp remounts(socket, old_form) do
    new_form = socket.assigns[:editor_form]

    if is_map(old_form) and is_map(new_form) and old_form != new_form do
      # Compared as drawn (`RichTextRemote.drawn/1`): blocks that differ only
      # in their keys, as an undo's stored value and A's posted one do, draw
      # the same and keep the editor.
      rows =
        for {path, _was, _now} <-
              RichTextRemote.changes(socket.assigns[:editor_schema], old_form, new_form),
            RowDraws.row?(path),
            uniq: true,
            do: RichTextRemote.input_name(Enum.drop(path, -1))

      bump(socket, rows)
    else
      socket
    end
  end

  defp bump(socket, []), do: socket

  defp bump(socket, rows) do
    counts =
      Enum.reduce(rows, socket.assigns[:editor_row_mounts] || %{}, fn row, acc ->
        Map.update(acc, row, 1, &(&1 + 1))
      end)

    assign(socket, editor_row_mounts: counts)
  end

  @doc """
  The count for the object at input path `path` (`doc[rows][0]`,
  `doc[sections][0].items[1]`): its own row's and each outer row's, so an
  editor in a row inside a row that moved remounts too. 0 for none.
  """
  def count(counts, path) when is_map(counts) and map_size(counts) > 0 and is_binary(path) do
    ~r/\[\d+\]/
    |> Regex.scan(path, return: :index)
    |> Enum.map(fn [{at, len}] -> Map.get(counts, binary_part(path, 0, at + len), 0) end)
    |> Enum.sum()
  end

  def count(_counts, _path), do: 0

  @doc """
  The counts as the fields draw them. A socket that rejoined a page drawn
  before row rich text ids took the row's key (`RejoinForm.loaded/1`) also
  carries `index_ids: true`, and `CompositeField` draws those ids by index.
  """
  def drawn(assigns) do
    counts = assigns[:editor_row_mounts] || %{}

    counts =
      cond do
        assigns[:editor_rt_index_ids] == true -> Map.put(counts, :index_ids, true)
        assigns[:editor_row_index_ids] == true -> Map.put(counts, :row_index_ids, true)
        true -> counts
      end

    # A page drawn before outer rows took their keys too
    # (task-7955122ee0f2522c): its inner ids keep the outer indexes.
    counts =
      if assigns[:editor_outer_index_ids] == true,
        do: Map.put(counts, :outer_index_ids, true),
        else: counts

    # A page drawn before a key two rows share was told apart by its copy
    # (task-11d684cdb7f6fdaa): those rows keep their indexes.
    counts =
      if assigns[:editor_shared_index_ids] == true,
        do: Map.put(counts, :shared_index_ids, true),
        else: counts

    # A page drawn before the desk's dialog told a shared key apart by its
    # copy (task-65892f12368a60c3): its dialog keeps the index.
    counts =
      if assigns[:editor_dialog_index_ids] == true,
        do: Map.put(counts, :dialog_index_ids, true),
        else: counts

    # A page drawn before inner item containers took the outer rows' keys
    # (task-8fcca3149813ccb9): its item ids keep the outer indexes.
    counts =
      if assigns[:editor_item_index_ids] == true,
        do: Map.put(counts, :item_index_ids, true),
        else: counts

    # A stopped page drawn before a formatted language text was named by its row
    # (task-90caad34d3ee6304): its editors keep the names they had.
    if assigns[:editor_field_language_ids] == true,
      do: Map.put(counts, :field_language_ids, true),
      else: counts
  end

  @doc """
  `data-bp-rt-ids` on the editor form: \"languages\" when so and a formatted
  language text in an object or a row is named by it too
  (task-90caad34d3ee6304), \"items\" when so but that text by its field alone
  and the ids of
  inner item containers name their outer rows by key too
  (task-8fcca3149813ccb9), \"dialogs\" when so but those by the outer
  indexes and the desk's
  dialog tells a shared key apart by its copy too (task-65892f12368a60c3),
  \"copies\" when a row's rich text
  and its text inputs are drawn under the keys of the row and of each row
  it sits in, a key rows share told apart by its copy
  (task-11d684cdb7f6fdaa), \"paths\" when so but a shared key by index
  (task-7955122ee0f2522c), \"rows\" when under the row's key only
  and the outer rows' indexes (task-7fbf731712a3ab96),
  \"key\" when only its rich text is (a page drawn before), nil when
  neither is.
  """
  def ids_attr(assigns) do
    cond do
      assigns[:editor_rt_index_ids] == true -> nil
      assigns[:editor_row_index_ids] == true -> "key"
      assigns[:editor_outer_index_ids] == true -> "rows"
      assigns[:editor_shared_index_ids] == true -> "paths"
      assigns[:editor_dialog_index_ids] == true -> "copies"
      assigns[:editor_item_index_ids] == true -> "dialogs"
      assigns[:editor_field_language_ids] == true -> "items"
      true -> "languages"
    end
  end

  @max_bytes 16_384
  @max_rows 500
  @max_count 100_000

  @doc """
  The counts as the editor form carries them for the next join: JSON, or
  nil for none. `RowAt`'s counts (`{:at, path}`) stay on the socket.
  """
  def attr(assigns) do
    case assigns[:editor_row_mounts] do
      %{} = counts ->
        case Map.filter(counts, fn {path, _n} -> is_binary(path) end) do
          sent when map_size(sent) > 0 -> Jason.encode!(sent)
          _ -> nil
        end

      _ ->
        nil
    end
  end

  @doc """
  The counts a page sent at a join (`attr/1`'s JSON): a map of row input
  paths to counts, or `%{}` for a value that is not one. Bounded: a page
  only picks its own wrapper ids with it.
  """
  def parse(json) when is_binary(json) and byte_size(json) <= @max_bytes do
    with {:ok, %{} = counts} when map_size(counts) <= @max_rows <- Jason.decode(json),
         true <- Enum.all?(counts, &count?/1) do
      counts
    else
      _ -> %{}
    end
  end

  def parse(_json), do: %{}

  defp count?({"doc[" <> _ = path, n}),
    do: byte_size(path) <= 512 and is_integer(n) and n > 0 and n <= @max_count

  defp count?(_entry), do: false
end
