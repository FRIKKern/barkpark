defmodule BarkparkWeb.Studio.StudioLive.PostBases do
  @moduledoc """
  Recent document values drawn by this editor (task-9db9c20cd53351ab).

  A form post can arrive after several rows have been drawn, including a
  row saved by this editor's previous post. For a field that changed
  between those rows, a posted value that matches one of them is untouched.
  The target, widget picks and unsaved fields use the newest row the editor
  knows.
  """

  import Phoenix.Component, only: [assign: 3]

  alias Barkpark.Content.Forms
  alias BarkparkWeb.Studio.StudioLive.PostIdentity

  @limit 16

  @doc false
  def reset(socket), do: assign(socket, :editor_post_bases, nil)

  @doc false
  def remember(socket, doc) when is_map(doc) do
    base = snapshot(doc)
    bases = [base | Enum.reject(bases(socket), &(&1 === base))]
    assign(socket, :editor_post_bases, {PostIdentity.of(socket), Enum.take(bases, @limit)})
  end

  def remember(socket, _doc), do: reset(socket)

  @doc false
  def explicit_keys(socket) do
    assigns = socket.assigns

    List.wrap(assigns[:editor_post_target]) ++
      List.wrap(assigns[:editor_post_picks]) ++
      Enum.to_list(assigns[:editor_unsaved_keys] || MapSet.new())
  end

  @doc """
  Whether a version the page has had holds `value` at `path`, a path in `form`: a row on
  the way is any with the same `_key`, and one without a key any without one.
  """
  def held?(socket, form, path, value),
    do: Enum.any?(bases(socket), &at?(&1.content, form, path, value))

  defp at?(was, _now, [], value), do: (was || "") == value

  defp at?(was, now, [i | path], value) when is_integer(i) and is_list(was) and is_list(now) do
    row = Enum.at(now, i)
    Enum.any?(was, &(key(&1) == key(row) and at?(&1, row, path, value)))
  end

  defp at?(%{} = was, %{} = now, [key | path], value), do: at?(was[key], now[key], path, value)
  defp at?(_was, _now, _path, _value), do: false

  defp key(%{"_key" => key}), do: key
  defp key(_row), do: nil

  # A named input identifies a form change whose sibling values may be stale.
  @doc false
  def untouched_keys(%{assigns: %{editor_post_path: [_ | _]}} = socket, posted) do
    case bases(socket) do
      [latest | previous] = bases ->
        own = snapshot(socket.assigns.editor_doc)

        candidates =
          posted
          |> Map.drop(explicit_keys(socket))
          |> Map.filter(fn {key, _} ->
            newest = value(latest, key)
            value(own, key) !== newest or Enum.any?(previous, &(value(&1, key) !== newest))
          end)

        type = socket.assigns[:editor_type]
        schema = socket.assigns[:editor_schema]

        edits =
          Enum.reduce_while(bases, candidates, fn base, remaining ->
            if map_size(remaining) == 0 do
              {:halt, remaining}
            else
              {:cont, Map.take(remaining, Forms.edited_keys(base, type, schema, remaining))}
            end
          end)

        Map.keys(candidates) -- Map.keys(edits)

      _ ->
        []
    end
  end

  def untouched_keys(_socket, _posted), do: []

  # The title input draws an empty string for a nil column.
  defp snapshot(doc) do
    %{
      content: Map.get(doc, :content) || %{},
      title: Map.get(doc, :title) || ""
    }
  end

  defp bases(socket) do
    case socket.assigns[:editor_post_bases] do
      {key, bases} when is_binary(key) ->
        if key == PostIdentity.of(socket), do: bases, else: []

      _ ->
        []
    end
  end

  defp value(base, "title"), do: Map.get(base, :title)
  defp value(base, key), do: Map.fetch(base.content, key)
end
