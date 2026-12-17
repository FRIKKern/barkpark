defmodule BarkparkWeb.Studio.StudioLive.Handlers.FreshRemove do
  @moduledoc """
  A tree codelist's Remove checks the store first (task-39426106a2913be5),
  in the desk and the old Studio.

  A Remove is handled from this editor's copy of the document. Another
  editor's pick can land before that copy hears of it. Built from the copy,
  the Remove unset the field, and their new code was lost with no word to
  anyone.

  So the value at the Remove's path is read from the store first, and
  compared with the newest stored row this editor's tab has seen
  (`Lifecycle.base_doc/1`: its own last read or save, or another editor's
  save once that save has reached this tab). Not with the form buffer: the
  buffer also holds this editor's own unsaved values, a pick the store
  refused among them, and those are not another editor's change (#32833
  review). Both sides go through `Forms.doc_to_form/2`, the round trip the
  buffer is made by.

    * The same: the Remove goes ahead, as before. A change to a sibling key
      of the same object is not a reason to stop it; the save keeps that
      key as stored.
    * Not the same: someone else's value landed there unseen, and nothing
      is written. Theirs stays, and this page draws it when their save
      reaches it, as the TanStack Studio keeps another editor's newer value.
    * The store cannot be read: the Remove goes ahead, as before.

  That newest row is what this editor's process has seen, not what its
  page has drawn: another editor's save can reach the process and not yet
  the browser (task-ddc9b1c2092da1cf). So the Remove button also carries
  the value its page drew (`was`), and the stored value must be that one,
  or the page drew this editor's own unsaved value at the path (a refused
  pick) over the row it has seen. Otherwise nothing is written. A page
  that drew a stored value that is no code ("kept as stored") carries
  `was: nil`, and the store must still hold a value that is no code. A
  Remove that carries no `was` is checked against the row seen alone.

  The row read here fences the write (task-5e1d9392f218d146): `check/3`
  hands back its `{doc_id, rev}`, and the save writes only while the store
  still holds that row. A pick that lands in the milliseconds between this
  read and the write moved it, and nothing is written.

  Rebuilt from #28006 (never merged) on today's main.
  """
  alias Barkpark.Content
  alias Barkpark.Content.Forms
  alias BarkparkWeb.ScopeHelpers
  alias BarkparkWeb.Studio.StudioLive.Handlers.Lifecycle

  @doc """
  `{:ok, {doc_id, rev}}`, the row read, when the value at `path` in the
  store is the one in the newest stored row this tab has seen and the one
  the page drew (`{:ok, was}`; `:error` when the press carried none); `:ok`
  when the store cannot be read; `:moved` when it is not.
  """
  @spec check(Phoenix.LiveView.Socket.t(), [String.t() | integer()], {:ok, term()} | :error) ::
          {:ok, {String.t(), term()}} | :ok | :moved
  def check(socket, path, drawn \\ :error)

  def check(socket, [key | rest], drawn) when is_binary(key) do
    assigns = socket.assigns

    with %{doc_id: id} = seen when is_binary(id) <- Lifecycle.base_doc(socket),
         type when is_binary(type) <- assigns[:editor_type],
         {%{} = now, _, _} <-
           Content.fetch_doc_with_draft(
             type,
             Content.published_id(id),
             assigns.dataset,
             ScopeHelpers.scope_opts(socket)
           ) do
      schema = assigns[:editor_schema]
      stored = Forms.doc_to_form(now, schema)
      seen = Forms.doc_to_form(seen, schema)
      held = at(Map.get(stored, key), rest)
      own = at(Map.get(assigns[:editor_form] || %{}, key), rest)

      if held == at(Map.get(seen, key), rest) and drew?(drawn, held, own),
        do: {:ok, {now.doc_id, now.rev}},
        else: :moved
    else
      _ -> :ok
    end
  end

  def check(_socket, _path, _drawn), do: :ok

  @doc """
  Whether the store no longer holds `row` (`{doc_id, rev}`, from `check/3`)
  as the document's newest row. A store that cannot be read has not moved.
  """
  @spec moved?(Phoenix.LiveView.Socket.t(), {String.t(), term()}) :: boolean()
  def moved?(socket, {id, rev}) do
    assigns = socket.assigns

    case Content.fetch_doc_with_draft(
           assigns[:editor_type],
           Content.published_id(id),
           assigns.dataset,
           ScopeHelpers.scope_opts(socket)
         ) do
      {%{} = now, _, _} -> {now.doc_id, now.rev} != {id, rev}
      _ -> false
    end
  end

  defp drew?(:error, _held, _own), do: true
  defp drew?({:ok, nil}, held, own), do: no_code?(held) or no_code?(own)
  defp drew?({:ok, was}, held, own), do: was in [held, own]

  defp no_code?(value), do: not (is_nil(value) or is_binary(value))

  defp at(value, []), do: value

  defp at(value, [i | rest]) when is_list(value) and is_integer(i),
    do: value |> Enum.at(i) |> at(rest)

  defp at(%{} = value, [key | rest]) when not is_struct(value) and is_binary(key),
    do: value |> Map.get(key) |> at(rest)

  defp at(_value, _path), do: nil
end
