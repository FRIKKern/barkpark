defmodule BarkparkWeb.Studio.StudioLive.PostedEdits do
  @moduledoc """
  What the form buffer takes from a post (task-a4ded0be5c8ec3cb).

  ## The model

  The buffer takes the fields that reach the write, whether the post was
  written or changed nothing. It keeps the value it already draws for a
  field still waiting for the page to take a remote save.

  ## The exception: a value from another editor

  The browser posts every drawn input on each change. A post that left the
  browser before another editor's save reached the page carries that
  editor's fields at their old values. `PostBases` leaves untouched values
  from a recent row out of both the write and the buffer. The buffer also keeps
  track of which remote fields are waiting for the page to show them.

  `remote/3` remembers each field a remote save changed in the buffer, with
  the value it put there. Such a field is *waiting* while the buffer still
  holds exactly that value and `editor_doc` is still the row from before the
  remote save. A waiting field's posted value is not taken when the save
  does not read it as an edit (`Barkpark.Content.Forms.edited_keys/4`, the
  code the write runs): it is what the page showed before the remote save.

  A field stops waiting when the buffer gets any other value for it (the
  person's own typing, a refused value, a pick), and all of them do when a
  save of this tab lands, because `editor_doc` is then the saved row.

  A rich text is taken with its custom blocks, inline objects and marks: the
  posted words over the blocks the tab last saw (`Forms.with_seen_blocks/4`),
  whether the save landed, changed nothing or was refused.

  The field a post is a change of (`RefusedSave.target/2`) is the person's
  own typing. A written post puts it in the buffer even while it waits, as
  before this module. A post that changed nothing keeps the remote value in
  the buffer and the field stops waiting, so the next written post takes it.
  """

  import Phoenix.Component, only: [assign: 2, assign: 3]

  alias Barkpark.Content.Forms
  alias BarkparkWeb.Components.FieldInputs
  alias BarkparkWeb.Studio.StudioLive.Handlers.Lifecycle
  alias BarkparkWeb.Studio.StudioLive.PostPath

  @doc """
  A remote save changed the buffer from `old_form` to `new_form`: each field
  that changed waits. `socket` still holds the `editor_doc` from before.
  """
  def remote(socket, old_form, new_form) when is_map(old_form) and is_map(new_form) do
    changed =
      for {key, value} <- new_form, Map.get(old_form, key) != value, into: %{}, do: {key, value}

    if changed == %{} do
      socket
    else
      assign(
        socket,
        :editor_remote_waiting,
        {base(socket), Map.merge(waiting_values(socket), changed)}
      )
    end
  end

  def remote(socket, _old_form, _new_form), do: socket

  @doc """
  The form buffer after `params` was written. `socket` is the socket from
  before the save, `params` the post in storage shape and `raw_params` the
  post as the browser sent it, both as `Forms.upsert_draft/6` was given them.
  """
  def into_form(socket, params, raw_params, saved_doc) do
    waiting = waiting(socket, socket.assigns[:editor_form] || %{}) -- target(socket)
    kept = old_values(socket, params, raw_params, waiting)
    params = with_seen_blocks(params, raw_params, socket)

    socket
    |> merge(PostPath.into_buffer(params, socket), kept)
    |> keep_references(saved_doc.content || %{}, socket.assigns[:editor_schema])
  end

  @doc """
  `socket` after a post that changed nothing against `editor_doc`: "Saved",
  and the buffer takes the post. A waiting field keeps the buffer's value;
  the one the post is a change of stops waiting.
  """
  def unchanged(socket, params, raw_params) do
    params = with_seen_blocks(params, raw_params, socket)
    form = socket.assigns[:editor_form] || %{}
    values = Map.drop(waiting_values(socket), target(socket))
    posted_form = merge(socket, PostPath.into_buffer(params, socket), waiting(socket, form))

    assign(socket,
      save_status: "Saved",
      editor_form: keep_references(posted_form, form, socket.assigns[:editor_schema]),
      editor_remote_waiting: {base(socket), values}
    )
  end

  # The picker posts each target id. When the buffer shows the same references
  # in the same order, keep their store shape, including the key on a blank row:
  # also inside an object, or the list there is drawn without its rows' keys and
  # the next choice in it cannot tell which row it is (task-084d5e8471b6e403).
  defp keep_references(form, stored, %{fields: fields}) when is_list(fields),
    do: keep_in(form, stored, fields)

  defp keep_references(form, _stored, _schema), do: form

  defp keep_in(form, stored, fields) do
    Enum.reduce(fields, form, fn
      %{"name" => name} = field, acc when is_map_key(acc, name) and is_map_key(stored, name) ->
        Map.update!(acc, name, &kept_reference(field, &1, stored[name]))

      _field, acc ->
        acc
    end)
  end

  defp kept_reference(%{"type" => "reference"}, now, stored) do
    if FieldInputs.reference_id(now) == FieldInputs.reference_id(stored), do: stored, else: now
  end

  defp kept_reference(%{"type" => "arrayOf", "of" => %{"type" => "reference"}}, now, stored)
       when is_list(now) and is_list(stored) do
    ids = fn rows -> Enum.map(rows, &FieldInputs.reference_id/1) end
    if ids.(now) == ids.(stored), do: stored, else: now
  end

  defp kept_reference(%{"type" => "composite", "fields" => subs}, %{} = now, %{} = stored)
       when is_list(subs) and not is_struct(now),
       do: keep_in(now, stored, subs)

  # Rows of objects, when they are the same rows in the same places.
  defp kept_reference(%{"type" => "arrayOf", "of" => of}, now, stored)
       when is_list(now) and is_list(stored) and length(now) == length(stored) do
    keys = fn rows -> Enum.map(rows, &(is_map(&1) && &1["_key"])) end

    if keys.(now) == keys.(stored),
      do: Enum.zip_with(now, stored, &kept_reference(member(of, &2), &1, &2)),
      else: now
  end

  defp kept_reference(_field, now, _stored), do: now

  defp member(of, row) when is_list(of),
    do: Forms.member_for(of, is_map(row) && row["_type"]) || %{}

  defp member(of, _row), do: of

  @doc """
  `values` (coerced posted fields) put into the form buffer. Every path
  that puts a post into the buffer goes through here: an unset key
  (`Forms.unset/0`) is nil in the buffer, as the form draws it, and the
  marker never reaches a render or the next post.
  """
  def put(socket, values), do: assign(socket, editor_form: buffer(socket, values))

  @doc "A post as the page sent it, in the shape the buffer holds."
  def shape(raw, socket) do
    raw
    |> Forms.coerce_params(socket.assigns[:editor_schema])
    |> with_seen_blocks(raw, socket)
  end

  @doc """
  `params` of a change the server built, which for a press in a list (Add,
  Remove, a move, Duplicate) is the whole form: each top-level rich text as
  blocks. The form holds HTML, and the write reads HTML against this tab's own
  row, which another editor's blocks are not in. A text that is what the tab
  last saw is no change of this write, and is left out. One written whole (a
  Revert, an undo, a paste) goes in as it is, HTML too.
  """
  def built(params, socket) do
    case Lifecycle.base_doc(socket) do
      %{content: %{} = seen} ->
        params
        |> Forms.seen_rich_texts(seen, socket.assigns[:editor_schema])
        |> Enum.reduce(params, fn {name, blocks}, acc ->
          cond do
            whole?(socket, name) -> acc
            blocks == seen[name] and name not in target(socket) -> Map.delete(acc, name)
            true -> Map.put(acc, name, blocks)
          end
        end)

      _ ->
        params
    end
  end

  defp with_seen_blocks(params, raw, socket) do
    case Lifecycle.base_doc(socket) do
      %{content: %{} = seen} ->
        raw = Map.reject(raw, fn {name, _value} -> whole?(socket, name) end)
        Forms.with_seen_blocks(params, raw, seen, socket.assigns[:editor_schema])

      _ ->
        params
    end
  end

  # A field the write stores exactly as given (`Fields.autosave_built/2`).
  defp whole?(socket, name),
    do: Map.get(socket.assigns[:editor_field_bases] || %{}, name) == :whole

  @doc "New values from a refused submit, excluding stale echoes of a remote save."
  def submit_changes(socket, raw) do
    form = socket.assigns[:editor_form] || %{}
    schema = socket.assigns[:editor_schema]

    # A fresh form holds input values (slug text, HTML, image JSON). Compare
    # those before parsing HTML can give unchanged blocks new keys. A previous
    # post may already have put storage values in the buffer.
    raw = Map.reject(raw, fn {key, value} -> value == form[key] end)
    params = shape(raw, socket)
    buffered = form |> Map.take(Map.keys(raw)) |> shape(socket)
    stale = old_values(socket, params, raw, waiting(socket, form))

    params
    |> Map.drop(stale)
    |> Forms.unset_as_nil()
    |> keep_references(buffered, schema)
    |> Map.reject(fn {key, value} -> value == buffered[key] end)
  end

  defp merge(socket, params, kept), do: buffer(socket, Map.drop(params, kept))

  defp buffer(socket, values),
    do: Map.merge(socket.assigns[:editor_form] || %{}, Forms.unset_as_nil(values))

  # The waiting fields whose posted value the save does not read as an edit.
  defp old_values(_socket, _params, _raw_params, []), do: []

  defp old_values(socket, params, raw_params, waiting) do
    schema = socket.assigns[:editor_schema]
    posted = params |> Forms.with_posted_rich_text(raw_params, schema) |> Map.take(waiting)

    waiting --
      Forms.edited_keys(socket.assigns[:editor_doc], socket.assigns[:editor_type], schema, posted)
  end

  defp waiting(socket, form),
    do: for({key, value} <- waiting_values(socket), Map.get(form, key) === value, do: key)

  # Remembered against one `editor_doc`; void for any other.
  defp waiting_values(socket) do
    case socket.assigns[:editor_remote_waiting] do
      {base, values} -> if base == base(socket), do: values, else: %{}
      _ -> %{}
    end
  end

  defp base(socket) do
    case socket.assigns[:editor_doc] do
      %{doc_id: id} = doc ->
        {socket.assigns[:editor_type], id, Map.get(doc, :rev), Map.get(doc, :updated_at)}

      _ ->
        nil
    end
  end

  # The post's target, and each pick it made on the widget drawn from the
  # newest version (`KeptPicks`, task-36b1558c058a5f3b).
  defp target(socket),
    do:
      List.wrap(socket.assigns[:editor_post_target]) ++
        List.wrap(socket.assigns[:editor_post_picks])
end
