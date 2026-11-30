defmodule BarkparkWeb.Studio.StudioLive.Handlers.TextRejoin do
  @moduledoc """
  A free-text post from a page that rejoined a new socket while another
  editor saved the field (task-4fc7383b936f606a), as `RichTextRemote.born/1`
  reads rich text (task-eeda66fac5af065f).

  The page keeps its `_bp_seen`, numbered by the old socket. The new
  socket's base is the store, so a post typed while the page was away was
  written as sent, over B's save, with no banner. A connected mount now
  sends each free-text field its stored value (`RemoteValues.born/1`). A
  post that did not take it (`RemoteValues.born_untaken?/3`) and differs
  from the store is held (`split/5`, `hold/2`): the store keeps its value,
  and A's words stay in the form, unsaved, with the banner. Typing on saves
  them, as after any hold the banner told. A field showing the stored value
  takes the number, and its posts read as before.

  A page that typed while away with no other save is held too: a banner
  that was not needed, never words lost without one (task-6496826d722a5a06).

  The hold stays on autosave (task-fe9d8741f0641f97). The page keeps
  reporting the old socket's number, so each autosave of the field is held
  again: the store keeps B's value, and the form A's latest words. Before,
  a field the banner named was written as typed on A's next key, so someone
  still typing saw the banner for one key and B's words were gone. An
  explicit Save writes A's words, and Reload takes the store's.

  A field other than the post's target whose posted value is a version the
  store held before is stale, not typed (task-727f65fc259d0c7b): the page
  showed it from before B's save. It was held under the banner, and A's
  next key wrote it over B's with the banner gone. It is put back to the
  store, never held, and the page's input is drawn the stored value.

  A string in a keyed row is read so too (task-3c61d26a746ae8ab, `rows/3`).
  Its row is found by its `_key`, and the page's number counts only while
  the store holds that row at the index the page posted it at
  (`RemoteValues.row_untaken?/4`). When the store holds the row elsewhere
  (B put a row in front, or took one out), the row's `ok` digest, bound to
  its `_key`, says what the page was shown (`RowConfirmed`,
  task-cdaec859d77b6f38): A's row as the store holds it is written, B's
  write there is held. A page with no digest for the row is held, as a
  spare banner, never A's words in B's row.

  The hold stays on autosave while the banner pauses the row's field and
  the hold's path names the row (`HeldFields.hold_paths/2`): after B put a row in front, the page draws
  A's row at an index whose number it took with no input there. A keyless
  row is not read, as before: B can swap keyless rows and keep their
  count, so A's words could be held in B's row.
  """

  import Phoenix.Component, only: [assign: 3]

  alias Barkpark.Content.Revisions
  alias BarkparkWeb.ScopeHelpers
  alias BarkparkWeb.Studio.StudioLive.Path

  alias BarkparkWeb.Studio.StudioLive.Handlers.Lifecycle
  alias BarkparkWeb.Studio.StudioLive.Handlers.PlainRowText
  alias BarkparkWeb.Studio.StudioLive.Handlers.RemoteValues
  alias BarkparkWeb.Studio.StudioLive.Handlers.RowConfirmed
  alias BarkparkWeb.Studio.StudioLive.Handlers.TextConfirmed
  alias BarkparkWeb.Studio.StudioLive.Handlers.TextUnderLock

  @doc """
  `{doc, typed}`: the post with each held field put back to the stored
  value, and the held fields with A's words and the stored value
  (`[{key, words, stored}]`). `units` are every free-text field the post
  carries, not only its target (#28830 r1 review, B1): a post from before
  the rejoin carries the whole form as the page showed it, and an explicit
  Save is one too (B2). `on` is `:autosave` or `:save`: only a Save writes
  a field the banner names.
  """
  def split(socket, units, seen, doc, targets \\ [], on \\ :save)

  def split(socket, units, seen, doc, targets, on) when is_binary(seen) and is_map(doc) do
    schema = socket.assigns[:editor_schema]

    typed =
      case Lifecycle.base_doc(socket) do
        %{} = base ->
          text =
            Map.put(if(is_map(base.content), do: base.content, else: %{}), "title", base.title)

          for unit <- Enum.uniq(units),
              key = at(unit),
              on == :autosave or not told?(socket, key),
              mine = RemoteValues.value_at(doc, key),
              stored = stored(text, unit, doc),
              is_binary(mine) and is_binary(stored) and mine != stored,
              untaken?(socket, {schema, seen, text, doc}, unit, stored),
              do: {key, mine, stored}

        _ ->
          []
      end

    {Enum.reduce(typed, doc, fn {key, _mine, stored}, d -> RemoteValues.put_at(d, key, stored) end),
     stale(socket, typed, targets, doc)}
  end

  def split(_socket, _units, _seen, doc, _targets, _on), do: {doc, []}

  @doc """
  Each string of a keyed row the post names a `_key` for, as
  `{at, posted}`: its path in the folded form `doc`, where the fold put the
  row of that `_key` (`Fields.fold_dot_paths/2`), and the path the page
  posted it at. `split/6` reads them with its `units`.
  """
  def rows(socket, params, doc) when is_map(params) and is_map(doc) do
    # A `_key` the post names twice is left out, as a keyless row is.
    posted =
      for {name, k} <- params,
          is_binary(name) and String.starts_with?(name, "doc[") and is_binary(k) and k != "",
          [key, i, "_key"] when is_binary(key) and is_integer(i) <- [Path.parse_path(name)],
          do: {{key, k}, i}

    posted =
      for {at, [i]} <- Enum.group_by(posted, &elem(&1, 0), &elem(&1, 1)), into: %{}, do: {at, i}

    for [key, j, sub] = at <- RemoteValues.row_units(socket.assigns[:editor_schema], doc),
        {:ok, i} <- [Map.fetch(posted, {key, row_key(doc, key, j)})],
        do: {at, [key, i, sub]}
  end

  def rows(_socket, _params, _doc), do: []

  @doc """
  The row string a post is a change of, at its path in the folded form
  (`rows/3`), when the post's target (`path`) is one: a target for the stale
  rule (`split/6`) as a top-level field is. The array field the post names
  is the only target `units/4` gives it, so A's own row words were read as
  stale whenever a revision once held them, and the page was drawn B's value
  over them (task-816d114eeff198ad).
  """
  def row_targets(rows, path) when is_list(path),
    do: for({at, ^path} <- rows, do: at)

  def row_targets(_rows, _path), do: []

  defp at({at, _posted}), do: at
  defp at(key), do: key

  # A row string's stored value is its row's, found by `_key`: none when
  # the store holds that `_key` twice (#29476 review).
  defp stored(text, {[key, j, sub], _posted}, doc) do
    k = row_key(doc, key, j)

    with rows when is_list(rows) <- Map.get(text, key),
         [%{} = row] <- Enum.filter(rows, &match?(%{"_key" => ^k}, &1)),
         do: Map.get(row, sub),
         else: (_ -> nil)
  end

  defp stored(text, key, _doc), do: RemoteValues.value_at(text, key)

  defp untaken?(socket, {_schema, seen, text, doc}, {[key, j, sub], posted}, stored) do
    k = row_key(doc, key, j)
    same_row? = row_key(text, key, Enum.at(posted, 1)) == k

    known = RowConfirmed.known(seen, posted, if(is_binary(k), do: [key, {:key, k}, sub]), stored)

    held_row?(socket, [key, {:key, k}, sub]) or
      RemoteValues.row_lagging?(socket, posted, seen, stored) or
      if(same_row?,
        do: RemoteValues.row_untaken?(socket, posted, seen, true) and known != :same,
        else: moved_untaken?(socket, posted, seen, stored, known)
      )
  end

  # A string of a row that names no one row (no `_key`, or a shared one),
  # by its index (`PlainRowText`, task-42658760bbb1641b).
  defp untaken?(socket, {_schema, seen, _text, _doc}, [_key, i, _sub] = path, stored)
       when is_integer(i),
       do: PlainRowText.untaken?(socket, seen, path, stored)

  defp untaken?(socket, {schema, seen, _text, _doc}, key, stored) do
    RemoteValues.free_text_at?(schema, key) and RemoteValues.born_untaken?(socket, key, seen) and
      not TextConfirmed.known?(seen, key, stored)
  end

  # The store holds another row where the page posted A's: B put a row in
  # front of it or took one out, on a live socket while the post was on its
  # way, or while the page was away (#29476 review, P6). A's row is the
  # store's by its `_key` (`stored/3`). Held when what this socket sent the
  # page there, under the number it reports, is not what the store holds:
  # B wrote A's row. A number this socket cannot read (a rejoin's, or 0) is
  # held as the page numbers it (`RemoteValues.row_untaken?/4`): nothing says
  # what the page showed. The row's `ok` digest says it, and survives a
  # rejoin and A's own autosaves (`RowConfirmed`, task-cdaec859d77b6f38,
  # task-56414a7170c86c14): when the page holds one, it decides.
  defp moved_untaken?(_socket, _posted, _seen, _stored, :same), do: false
  defp moved_untaken?(_socket, _posted, _seen, _stored, :other), do: true

  defp moved_untaken?(socket, posted, seen, stored, :none) do
    case RemoteValues.row_drew(socket, posted, seen) do
      {:ok, drew} -> drew != stored
      :error -> RemoteValues.row_untaken?(socket, posted, seen, false)
    end
  end

  # The row string a rejoin hold paused and still names, by its row's `_key`.
  defp held_row?(socket, [key | _] = keyed) do
    a = socket.assigns

    a[:doc_conflict] == true and key in (a[:editor_text_paused] || []) and
      keyed in Map.values(a[:editor_held_paths] || %{})
  end

  defp row_key(form, key, i) when is_integer(i) do
    with rows when is_list(rows) <- Map.get(form, key),
         %{"_key" => k} when is_binary(k) <- Enum.at(rows, i),
         do: k,
         else: (_ -> nil)
  end

  defp unique_key(form, key, i) do
    k = row_key(form, key, i)
    rows = Map.get(form, key)

    if is_binary(k) and Enum.count(rows, &match?(%{"_key" => ^k}, &1)) == 1, do: k
  end

  # Each field other than the target whose posted value a stored version
  # held is tagged `:stale`. The store is asked only for such a field.
  defp stale(socket, typed, targets, doc) do
    Enum.map(typed, fn {key, mine, stored} = entry ->
      if key not in targets and held_before?(socket, revision_path(key, doc), mine),
        do: {key, mine, stored, :stale},
        else: entry
    end)
  end

  defp held_before?(
         %{assigns: %{editor_doc: %{doc_id: id}, editor_type: type}} = socket,
         key,
         mine
       )
       when is_binary(id) and is_binary(type),
       do:
         Revisions.revision_holds?(
           id,
           type,
           socket.assigns.dataset,
           key,
           mine,
           ScopeHelpers.scope_opts(socket)
         )

  defp held_before?(_socket, _key, _mine), do: false

  # A row string is asked of each revision by its row's `_key`: B may have
  # moved the rows since, and the row at its index was another (#29476
  # review, P2d).
  # A row that names no one row is asked of none (`PlainRowText`).
  defp revision_path([key, j, sub], doc) when is_integer(j),
    do: {:row, key, unique_key(doc, key, j), sub}

  defp revision_path(key, _doc), do: key

  @doc """
  `{targets, units}` of an autosave: its target (and the text subfield it
  changed), and those with every free-text field the post carries.
  """
  def units(schema, keys, path, doc) do
    targets = RemoteValues.units(keys, RemoteValues.text_path(schema, keys, path))
    {targets, targets ++ RemoteValues.text_units(schema, doc)}
  end

  @doc """
  The fields whose autosave a hold paused, until a Save or Reload: the
  banner says so (`editor_text_paused`, `Editor.doc_conflict_banner/1`).

  A's words for each held field in the form, unsaved, with the banner, and
  drawn into the page's input. The desk redraws its form on a rejoin, so
  the input already showed the stored value: the banner said A's words were
  kept, and A's next key saved the stored text over them (#28830 r1 review,
  B3). The input takes A's words while it still shows the stored value
  (bp-array-focus.js `takeFocused`); one still showing A's words keeps them.
  """
  def hold(socket, typed, on \\ :autosave)

  def hold(socket, [], _on), do: assign(socket, :editor_text_paused, [])

  def hold(socket, typed, on) do
    {stale, typed} = Enum.split_with(typed, &(tuple_size(&1) == 4))

    socket
    |> assign(:editor_text_paused, typed |> Enum.map(&top(elem(&1, 0))) |> Enum.uniq())
    |> held(typed)
    |> drawn(stale)
    |> named(stale, on)
  end

  # An explicit Save that put a field back says so, not "Saved" (#28850 r1
  # review): the post may be A's own edit back to an earlier version. The
  # banner names the field, which shows the stored value; typing on saves.
  defp named(socket, [_ | _] = stale, :save) do
    TextUnderLock.hold(
      socket,
      Enum.map(stale, &elem(&1, 0)),
      Enum.reduce(stale, socket.assigns[:editor_form] || %{}, fn {key, _mine, stored, :stale},
                                                                 form ->
        RemoteValues.put_at(form, key, stored)
      end)
    )
  end

  defp named(socket, _stale, _on), do: socket

  defp held(socket, []), do: socket

  defp held(socket, typed) do
    values =
      Map.new(typed, fn {key, mine, stored} ->
        {RemoteValues.input_name(key), %{value: mine, was: stored}}
      end)

    socket
    |> TextUnderLock.hold(
      Enum.map(typed, &elem(&1, 0)),
      Enum.reduce(typed, socket.assigns[:editor_form] || %{}, fn {key, mine, _stored}, form ->
        RemoteValues.put_at(form, key, mine)
      end)
    )
    |> Phoenix.LiveView.push_event("bp:form-remote-values", %{values: values})
  end

  # A stale field's input, still showing it, is drawn the stored value:
  # nothing redraws it (the form's value did not change), and `draw` sets
  # an input that is not focused (bp-array-focus.js).
  defp drawn(socket, []), do: socket

  defp drawn(socket, stale) do
    values =
      Map.new(stale, fn {key, mine, stored, :stale} ->
        {RemoteValues.input_name(key), %{value: stored, was: mine, draw: true}}
      end)

    Phoenix.LiveView.push_event(socket, "bp:form-remote-values", %{values: values})
  end

  # A field the banner already names was told: a Save writes A's words.
  defp told?(socket, key) do
    fields = socket.assigns[:editor_clash_fields] || []
    socket.assigns[:doc_conflict] == true and (fields == [] or top(key) in fields)
  end

  defp top([key | _]), do: key
  defp top(key), do: key
end
