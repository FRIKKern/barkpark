defmodule BarkparkWeb.Studio.Desk.RefBirth do
  @moduledoc """
  The parent follows the birth (J22): a reference field's Create
  (`Desk.RefCreate`) opens a new document that is stored only at its first
  edit (`Desk.NewDoc`). When that edit stores it, the field that asked for it
  is set to it, as TanStack's `onCreate` sets the reference "as soon as the
  server has the doc" (`app/src/components/RefInput.tsx`).

  At Create (`hold/3`) the page notes, for the new document's id only: the
  parent (the document in the pane the picker was in, read from the page's
  own panes, never from the event), the field, the value the field held then
  (`held`), and the page's scope. Only a top-level reference field of the
  parent's type that may point at the new document's type is noted, and only
  for a parent that is stored. A newer Create from the same field replaces
  the older note, as TanStack's newer choice wins.

  At the birth (`follow/1`, after every event the editor answers) the note is
  taken and spent, once:

    * The parent is written through the editor's own save
      (`Content.upsert_draft/6`), with the field alone, on the draft (or a
      draft forked from the published row), so its other fields are as the
      store holds them, and every open editor of the parent takes the change
      in through its own fold of another user's save.
    * Only while the field still holds `held` (`:field_expect`, checked under
      the document's lock): a field changed between Create and the birth, by
      anyone, is not written over.
    * Only in the scope the note was made in, for the type it was made for,
      and only when this page may write the parent: the same two questions
      the editor's own save asks (`Paper.write_denied?/1`,
      `Paper.grant_target_denied?/3`).
    * A birth that was refused stores nothing and is no birth: nothing is
      written, and the note waits for the next edit.
  """

  import Phoenix.Component, only: [assign: 3]

  require Logger

  alias Barkpark.Content
  alias Barkpark.Content.Document
  alias Barkpark.Content.Forms
  alias Barkpark.Media.Storage.Access, as: MediaAccess
  alias BarkparkWeb.Components.FieldInputs
  alias BarkparkWeb.ScopeHelpers
  alias BarkparkWeb.Studio.StudioLive.Shared
  alias BarkparkWeb.Studio.StudioLive.Shared.Paper

  # Notes kept per page: Creates not yet born. The oldest go first.
  @kept 8

  @doc """
  At a reference field's Create: note the parent for the new document
  `next` (`RefCreate.attach/3` named the field), when the pane `desk-pane`
  holds a stored document whose type's field may point at `next`'s type.
  Anything else notes nothing.
  """
  @spec hold(Phoenix.LiveView.Socket.t(), map(), map()) :: Phoenix.LiveView.Socket.t()
  def hold(socket, %{kind: :doc, id: id, type: type, parent_ref_path: path}, params)
      when is_binary(path) do
    opts = Shared.hook_opts(socket)
    dataset = socket.assigns.dataset

    with %{kind: :doc, id: parent_id, type: parent_type} when is_binary(parent_id) <-
           pane(socket.assigns[:chain] || [], params["desk-pane"]),
         {:ok, schema} <- Content.resolve_schema(parent_type, dataset, opts),
         true <- type in targets(schema, path),
         {%Document{content: content}, _draft?, _published?} <-
           Content.fetch_doc_with_draft(parent_type, parent_id, dataset, opts) do
      note = %{
        type: type,
        parent_type: parent_type,
        parent_id: Content.published_id(parent_id),
        path: path,
        held: (content || %{})[path],
        scope: scope(socket),
        at: System.unique_integer([:monotonic])
      }

      notes =
        (socket.assigns[:desk_ref_births] || %{})
        |> Map.reject(fn {_id, n} -> {n.parent_id, n.path} == {note.parent_id, path} end)
        |> Map.put(id, note)
        |> Enum.sort_by(fn {_id, n} -> -n.at end)
        |> Enum.take(@kept)
        |> Map.new()

      assign(socket, :desk_ref_births, notes)
    else
      _ -> socket
    end
  end

  def hold(socket, _next, _params), do: socket

  @doc """
  After an event the editor answered: when it stored a new document a note
  waits for, set the parent's field to it (the rules are in the moduledoc).
  The note is spent either way.
  """
  @spec follow(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def follow(
        %{
          assigns: %{
            desk_ref_births: %{} = notes,
            desk_new: %{id: id},
            editor_doc: %Document{doc_id: doc_id, rev: rev},
            editor_type: type
          }
        } = socket
      )
      when is_binary(rev) and is_map_key(notes, id) do
    if Content.published_id(doc_id) == id do
      note = Map.fetch!(notes, id)
      socket = assign(socket, :desk_ref_births, Map.delete(notes, id))
      if note.type == type and note.scope == scope(socket), do: write(socket, note, id)
      socket
    else
      socket
    end
  end

  def follow(socket), do: socket

  # The parent's field, set to the new document, through the editor's save.
  defp write(socket, note, id) do
    %{parent_type: type, parent_id: parent_id, path: path} = note
    dataset = socket.assigns.dataset
    opts = Shared.hook_opts(socket)

    with false <- Paper.write_denied?(socket),
         false <- Paper.grant_target_denied?(socket, type, parent_id),
         {:ok, schema} <- Content.resolve_schema(type, dataset, opts),
         {%Document{} = parent, _draft?, _published?} <-
           Content.fetch_doc_with_draft(type, parent_id, dataset, opts),
         false <- MediaAccess.metadata_write_denied?(socket, type, parent) do
      params = Forms.coerce_params(%{path => id}, schema)
      expect = [field_expect: %{path => note.held}]

      case Content.upsert_draft(parent, type, schema, params, dataset, expect ++ opts) do
        {:ok, _saved, _errors} ->
          :ok

        {:error, reason} ->
          Logger.info("desk.ref_birth parent=#{inspect(parent_id)} not set: #{inspect(reason)}")
      end
    end
  end

  # The pane the picker was in, by its index in the page's own panes.
  defp pane(chain, index) do
    case Integer.parse(to_string(index)) do
      {i, ""} when i >= 0 -> Enum.at(chain, i)
      _ -> nil
    end
  end

  # The types a top-level reference field `path` of `schema` may point at.
  defp targets(schema, path) do
    case Enum.find(Map.get(schema, :fields) || [], &(&1["name"] == path)) do
      %{"type" => "reference"} = field -> FieldInputs.reference_types(field)
      _ -> []
    end
  end

  defp scope(socket) do
    {socket.assigns.dataset,
     socket |> ScopeHelpers.scope_opts() |> Keyword.take([:workspace_id, :project_id])}
  end
end
