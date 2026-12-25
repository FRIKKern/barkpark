defmodule BarkparkWeb.Studio.StudioLive.RejoinWords do
  @moduledoc """
  Words written while the connection was down, sent when it is back
  (task-39a0fec32d005c71). The page's half is `bp-rejoin-words.js`.

  ## Which fields

  The page always sends a field the server can tell somebody else saved
  meanwhile: free text (`TextRejoin`, `TextConfirmed`, `PlainRowText`)
  and rich text (`TextConfirmed` at the top, `RichTextRemote` in objects and
  rows). `attr/1` names them to the page, by input name with every row as `[]`.
  A rich text in an object or a row names itself (`data-pt-subfield`). Any
  other field is written as it is, so the page sends it only when the store
  still holds the value it was written on.

  ## One field in a post

  The page posts the whole form, and after a rejoin some of it is what the page
  showed before the drop: a language's rich text, the pictures and references of
  a list, the input that has the focus. The new socket knows only the row it
  loaded, so an old value there read as this person's edit and was written over
  what another editor had saved. Such a post is therefore marked
  (`phx-value-_bp_only`) and is read as a change of its `_target` alone:
  `only/3` puts everything else back to the form's own value, after the fold has
  read each row by what the post says of it. A marked post can only write less.

  The posts come one after the other, so a hold the first one started is kept
  through the next (`around/3`, as `Fields.autosave_built/2` does), and each
  confirms its own field and no other (`own/2`): the page may show another value
  in a field the post left out.

  ## A choice in a list is not saved

  A choice made in a list while the connection was down is never sent (decided 25
  December 2026, task-f52ddf06af07cceb): it could be written over somebody
  else's. Neither is a switch, a reference or a picture, nor a language's rich text
  at the top, a date, a colour, a number, a slug, a link or a plain text of a
  language the page finds another value stored in since (what was written is shown
  in full, to be copied). The page
  shows what is stored and posts what the person had chosen, marked
  (`phx-value-_bp_told`). Nothing is written. Each field says that it is not saved,
  and what to do (`tell/2`, `RefusedSave.tell/2`), until it is changed or the
  message is closed.
  """
  use Gettext, backend: BarkparkWeb.Gettext

  import Phoenix.Component, only: [assign: 2]

  alias BarkparkWeb.Studio.StudioLive.Handlers.Fields
  alias BarkparkWeb.Studio.StudioLive.Handlers.HeldFields
  alias BarkparkWeb.Studio.StudioLive.Handlers.HeldSeed
  alias BarkparkWeb.Studio.StudioLive.Handlers.RemoteValues
  alias BarkparkWeb.Studio.StudioLive.Handlers.RichTextRemote.FormPath
  alias BarkparkWeb.Studio.StudioLive.Handlers.TextConfirmed
  alias BarkparkWeb.Studio.StudioLive.Path
  alias BarkparkWeb.Studio.StudioLive.PostedRows
  alias BarkparkWeb.Studio.StudioLive.RefusedSave
  alias BarkparkWeb.Studio.StudioLive.Shared

  @key "_bp_only"
  @told "_bp_told"
  # Of one post, as it comes from the page.
  @told_bytes 1_000_000
  @told_max 50

  @doc "The form's `data-bp-words`: `names/1` as JSON."
  def attr(schema), do: schema |> names() |> Jason.encode!()

  @doc """
  The input names of the fields a page may send by itself, each row's index
  left out (`doc[rows][].note`). A name that is free text in one member of a
  list and something else in another is not one.
  """
  def names(%{fields: fields} = schema) when is_list(fields) do
    title = if RemoteValues.free_text?(schema, "title"), do: [{"doc[title]", true}], else: []
    rich = for key <- TextConfirmed.rich_keys(schema), do: "doc[#{key}]"

    title
    |> Enum.concat(walk(fields, &"doc[#{&1}]", :top))
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.filter(fn {_name, text?} -> Enum.all?(text?) end)
    |> Enum.map(&elem(&1, 0))
    |> Enum.concat(rich)
    |> Enum.sort()
  end

  def names(_schema), do: []

  # `at`: the top, an object there, or a row. A list in an object at the top is
  # not read by the rejoin (`RowPath.units/2`), a list in a row is.
  defp walk(fields, name, at) do
    Enum.flat_map(fields, fn
      %{"name" => key, "type" => "composite", "fields" => subs}
      when is_binary(key) and is_list(subs) ->
        walk(subs, &"#{name.(key)}.#{&1}", if(at == :row, do: :row, else: :object))

      %{"name" => key, "type" => "arrayOf", "of" => of} when is_binary(key) ->
        for %{"type" => "composite", "fields" => subs} when is_list(subs) <- List.wrap(of),
            at != :object,
            name <- walk(subs, &"#{name.(key)}[].#{&1}", :row),
            do: name

      %{"name" => key} when is_binary(key) ->
        [{name.(key), RemoteValues.free_text?(%{fields: fields}, key)}]

      _ ->
        []
    end)
  end

  @doc "Whether the post is a change of its `_target` alone."
  def only?(params), do: is_map_key(params, @key)

  @doc "`folded` (the post after the fold) with its `doc` cut down to the one field."
  def only(%{"doc" => %{} = doc} = folded, params, socket) do
    if only?(params), do: Map.put(folded, "doc", change(doc, params, socket)), else: folded
  end

  def only(folded, _params, _socket), do: folded

  defp change(doc, params, socket) do
    case target(params) do
      [key] ->
        Map.take(doc, [key])

      [key | _] = posted ->
        form = socket.assigns[:editor_form] || %{}
        {form, _held} = HeldFields.stored(socket, HeldSeed.form(socket, form), [key])

        case PostedRows.form_path(form, PostedRows.keys(params), posted) do
          [_ | _] = path -> put(Map.take(form, [key]), path, {doc, params, socket})
          _ -> %{}
        end

      [] ->
        %{}
    end
  end

  # No value at the path in the post after the fold: the field is not there now, or
  # the fold took it out, as the desk does with an emptied language.
  defp put(form, path, {doc, params, socket}) do
    case FormPath.get(doc, path) do
      nil ->
        if emptied?(path, doc, params, socket),
          do: Fields.unset_language(form, Enum.drop(path, -1), List.last(path)),
          else: %{}

      value ->
        Path.put_value_at(form, path, value)
    end
  end

  defp emptied?([key | _] = path, doc, params, socket) do
    with [name] <- params["_target"],
         "" <- params[name],
         true <- is_map_key(doc, key),
         %{"type" => "localizedText"} <-
           Shared.find_field_by_path(socket, Enum.drop(path, -1)) do
      true
    else
      _ -> false
    end
  end

  @doc """
  The rows' strings (`TextRejoin.rows/3`, `PlainRowText.units/2`) the post
  carries what the page shows of: all of them, or its own field.
  """
  def own(units, params) do
    if only?(params), do: Enum.filter(units, &(posted_at(&1) == target(params))), else: units
  end

  defp posted_at({_at, posted}), do: posted
  defp posted_at(path), do: path

  @doc "`fun`'s write of a change of `keys`, with what an earlier post had held still held."
  def around(socket, keys, fun) do
    {_form, held} = HeldFields.stored(socket, %{}, keys)
    {:noreply, saved} = fun.()
    both = HeldFields.restore(saved, held)
    paused = Enum.flat_map([saved, both], &(&1.assigns[:editor_text_paused] || []))
    {:noreply, assign(both, editor_text_paused: Enum.uniq(paused))}
  end

  @doc "Whether the post only says what became of changes that were not sent."
  def told?(params), do: is_map_key(params, @told)

  @doc """
  Marks the field of each change the page names, `[%{"name", "mine", "gone", "wrote"}]`,
  as not saved. An empty list is the message's own Close.
  """
  def tell(params, socket) do
    with told when is_binary(told) and byte_size(told) <= @told_bytes <- params[@told],
         {:ok, changes} when is_list(changes) <- Jason.decode(told) do
      lines = changes |> Enum.take(@told_max) |> Enum.flat_map(&line(&1, socket))
      RefusedSave.tell(socket, lines)
    else
      _ -> socket
    end
  end

  # The message is at the top-level field, so a field inside it is named. A value
  # in a list (`doc[tags][1]`) has no name of its own.
  defp line(%{"name" => name} = change, socket) when is_binary(name) do
    with [key | rest] = path when is_binary(key) <- told_path(name),
         true <- key == "title" or Shared.find_field_by_path(socket, [key]) != nil do
      names = Enum.filter(rest, &is_binary/1)
      [{key, label(Shared.find_field_by_path(socket, path), names) <> reason(change)}]
    else
      _ -> []
    end
  end

  defp line(_change, _socket), do: []

  # A list of ticks in a row is named `doc[rows.0.tags][]`.
  defp told_path(name) do
    name
    |> Path.parse_path()
    |> Enum.flat_map(fn
      seg when is_binary(seg) -> seg |> String.split(".") |> Enum.map(&index/1)
      seg -> [seg]
    end)
  end

  defp label(_field, []), do: ""
  defp label(%{} = field, _names), do: "#{field["title"] || field["name"]}: "
  # The row is gone, or it is a language of a text.
  defp label(_field, names), do: "#{List.last(names)}: "

  # The words are the page's own, and are only shown back to it.
  defp reason(%{"mine" => mine, "wrote" => true}) when is_binary(mine) do
    gettext(
      "you wrote “%{mine}” while the connection was down, and it is not saved. Copy the words and put them in again.",
      mine: words(mine)
    )
  end

  defp reason(%{"mine" => mine, "gone" => true}) when is_binary(mine) do
    gettext(
      "you chose “%{mine}” while the connection was down. The field is no longer in the same place. Open it and check what is stored.",
      mine: words(mine)
    )
  end

  defp reason(%{"mine" => mine}) when is_binary(mine) do
    gettext(
      "you chose “%{mine}” while the connection was down. The field shows what is stored. Choose again to change it.",
      mine: words(mine)
    )
  end

  defp reason(_change) do
    gettext(
      "you changed this while the connection was down. The field shows what is stored. Change it again to save it."
    )
  end

  defp words(""), do: gettext("nothing")
  defp words(text), do: text

  # `doc[words][1]` comes split, its index as text.
  defp target(%{"_target" => ["doc", key | rest]}), do: [key | Enum.map(rest, &index/1)]
  defp target(%{"_target" => [name]}) when is_binary(name), do: Path.parse_path(name)
  defp target(_params), do: []

  defp index(seg) do
    case Integer.parse(seg) do
      {i, ""} when i >= 0 -> i
      _ -> seg
    end
  end
end
