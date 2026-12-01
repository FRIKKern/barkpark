defmodule BarkparkWeb.Studio.StudioLive.Handlers.FreshRemove do
  @moduledoc """
  A tree codelist's Remove checks the store first (task-39426106a2913be5),
  in the desk and the old Studio.

  A Remove is handled from this editor's copy of the document. Another
  editor's pick can land before that copy hears of it. Built from the copy,
  the Remove unset the field, and their new code was lost with no word to
  anyone.

  So the value at the Remove's path is read from the store first, and
  compared with the one this editor's page shows (its form buffer, which
  holds another editor's save once that save has reached this page). Both
  go through `Forms.doc_to_form/2`, the round trip the buffer was made by.

    * The same: the Remove goes ahead, as before. A change to a sibling key
      of the same object is not a reason to stop it; the save keeps that
      key as stored.
    * Not the same: someone else's value landed there unseen, and nothing
      is written. Theirs stays, and this page draws it when their save
      reaches it, as the TanStack Studio keeps another editor's newer value.
    * The store cannot be read: the Remove goes ahead, as before.

  The few milliseconds between this read and the write have no fence.

  Rebuilt from #28006 (never merged) on today's main.
  """
  alias Barkpark.Content
  alias Barkpark.Content.Forms
  alias BarkparkWeb.ScopeHelpers

  @doc """
  `:ok` when the value at `path` in the store is the one `form` (the
  editor's buffer) shows, or the store cannot be read; `:moved` when it is
  not.
  """
  @spec check(Phoenix.LiveView.Socket.t(), map(), [String.t() | integer()]) :: :ok | :moved
  def check(socket, form, [key | rest]) when is_binary(key) do
    assigns = socket.assigns

    with %{doc_id: id} when is_binary(id) <- assigns[:editor_doc],
         type when is_binary(type) <- assigns[:editor_type],
         {%{} = now, _, _} <-
           Content.fetch_doc_with_draft(
             type,
             Content.published_id(id),
             assigns.dataset,
             ScopeHelpers.scope_opts(socket)
           ) do
      stored = Forms.doc_to_form(now, assigns[:editor_schema])
      if at(Map.get(stored, key), rest) == at(Map.get(form, key), rest), do: :ok, else: :moved
    else
      _ -> :ok
    end
  end

  def check(_socket, _form, _path), do: :ok

  defp at(value, []), do: value

  defp at(value, [i | rest]) when is_list(value) and is_integer(i),
    do: value |> Enum.at(i) |> at(rest)

  defp at(%{} = value, [key | rest]) when not is_struct(value) and is_binary(key),
    do: value |> Map.get(key) |> at(rest)

  defp at(_value, _path), do: nil
end
