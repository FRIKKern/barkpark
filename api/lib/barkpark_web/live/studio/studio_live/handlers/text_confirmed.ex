defmodule BarkparkWeb.Studio.StudioLive.Handlers.TextConfirmed do
  @moduledoc """
  The value of each free-text field the server last confirmed the page
  shows, carried by the page across a socket rejoin (task-fe9d8741f0641f97).

  A page that rejoins a new socket keeps its `_bp_seen` numbers, which only
  the old socket could read (`TextRejoin`). A post typed on a value the new
  socket never sent was held, but the hold could not tell a wifi blip with
  nobody else saving from a save B made while A was away. So the page also
  keeps, per field, a digest of the last value the server confirmed it shows
  (`"ok"` in `_bp_seen`):

    * drawn with the form (`drawn/2`),
    * sent after each post whose value the store holds as posted
      (`confirm/3`, `bp:form-confirmed`),
    * and beside each value the server pushes (`oks/1`), which
      bp-array-focus.js takes only when the field shows that value.

  On a rejoined socket, a post whose digest is the store's (`known?/3`) was
  typed on the store: it is read as any post. One whose digest differs, or
  has none, is held unless `TextRejoin.autosave/5` can recover the title
  and merge both edits.

  The digest is the server's own: 64 bits of sha256, as 16 hex characters
  (`digest/1`). The page never computes one, it only keeps what it was
  sent. It was a 27-bit `:erlang.phash2/1`, where a collision read a page
  typed on another value as typed on the store, and wrote over it
  (task-8a35dcc94956b8aa).

  A top-level rich text keeps one too, under its input name (`doc[body]`):
  the digest of the HTML its editor draws (`CompositeField.drawn_html/1`).
  Its wrapper is phx-update="ignore" and has the same id after a rejoin,
  so the page keeps the editor it had while the new socket reads the new
  store (#28933 review). It is drawn with the form, confirmed after a post
  the store holds as it draws (`confirm/3`), and again whenever the wrapper
  is drawn anew (`redrawn/2`, `loaded/1`). A socket that mounted as a rejoin
  (`_mounts` > 0) reads a top-level post against that digest until it has
  drawn or confirmed the field itself (`rejoin_seen/4`).

  The digest is of the value, not of how the editor drew it. A page opened
  before an update keeps the editor the former version drew, over the same
  value: the digest matched, and its first word was stored without the blocks
  that drawing did not show (`old_drawings/3`). So the page also posts which
  drawing its editor has (`drawing/1`).
  """

  import Phoenix.Component, only: [assign: 2]
  import Phoenix.LiveView, only: [push_event: 3]

  alias Barkpark.Content.LegacyRichHtml
  alias Barkpark.Content.PortableText
  alias Barkpark.Content.PortableTextMerge
  alias BarkparkWeb.Components.Fields.CompositeField
  alias BarkparkWeb.Studio.StudioLive.Handlers.Lifecycle
  alias BarkparkWeb.Studio.StudioLive.Handlers.PlainRowText
  alias BarkparkWeb.Studio.StudioLive.Handlers.RemoteValues
  alias BarkparkWeb.Studio.StudioLive.Handlers.RowConfirmed
  alias BarkparkWeb.Studio.StudioLive.RejoinForm

  @event "bp:form-confirmed"
  @key "ok"

  # CHANGE THIS when a top-level rich text's editor is drawn otherwise than
  # before from the same value, and make `shown_whole?/1` the former drawing.
  @drawing "1"

  @doc "The `_bp_seen` key the digests sit under."
  def key, do: @key

  @doc """
  What the wrapper of the top-level rich text `name` (`doc[body]`) posts as
  `_bp_rt_drawing[]`: the drawing its editor has. It sits inside the
  `phx-update="ignore"` wrapper, so it goes with the editor, never with the
  server that draws the page around it.
  """
  def drawing(name), do: "#{name}|#{@drawing}"

  @doc """
  The socket with the top-level rich texts whose post (`posted`, the post's
  doc; `params`, all of it) was typed in an editor a former version drew,
  which did not show all of the stored value. Their posts are read as typed on
  a value not known, by an autosave and by a Save (`UnderLock.top/4`): the
  store is kept and the words are held, until the field is drawn anew.

  Such a page names no drawing, or another one, and its text names no block,
  object or annotation. A text the former drawing showed whole is not held.
  """
  def old_drawings(socket, params, posted) when is_map(posted) do
    drawn = List.wrap(params["_bp_rt_drawing"])
    known = seen_oks(params["_bp_seen"])
    content = stored_content(socket)

    old =
      for key <- rich_keys(socket.assigns[:editor_schema]),
          name = RemoteValues.input_name(key),
          html = Map.get(posted, key),
          is_binary(html),
          is_map_key(known, name),
          drawing(name) not in drawn,
          not names?(html),
          not shown_whole?(Map.get(content, key)),
          into: MapSet.new(),
          do: name

    if MapSet.size(old) == 0,
      do: socket,
      else: assign(socket, editor_rt_old: MapSet.union(old_drawn(socket), old))
  end

  def old_drawings(socket, _params, _posted), do: socket

  @doc "The input names of the fields `old_drawings/3` found, not drawn anew since."
  def old_drawn(socket), do: socket.assigns[:editor_rt_old] || MapSet.new()

  # The drawing before the first `@drawing`: the HTML of the blocks, cleaned as
  # a stored HTML string is (`LegacyRichHtml.for_editor/1`), which takes the
  # names of blocks, objects and annotations off.
  defp shown_whole?(stored) do
    if PortableText.value?(stored) do
      html = PortableText.to_html(stored)

      not names?(html) or
        PortableText.from_html(LegacyRichHtml.for_editor(html), stored) == stored
    else
      true
    end
  end

  defp names?(html), do: Regex.match?(~r/<[^<>]*\sdata-/, html)

  @doc "The digest of a free-text value."
  def digest(value) when is_binary(value),
    do: :crypto.hash(:sha256, value) |> binary_part(0, 8) |> Base.encode16(case: :lower)

  @doc "Per input name, the digest of each free-text value in `values` (`name => value`)."
  def oks(values) do
    for {name, value} <- values, is_binary(value), into: %{}, do: {name, digest(value)}
  end

  @doc "The digests a form drawn now starts from: each free-text value it shows."
  def drawn(schema, form) when is_map(form) do
    for(
      key <- RemoteValues.text_units(schema, form),
      value = RemoteValues.value_at(form, key),
      is_binary(value),
      into: %{},
      do: {RemoteValues.input_name(key), digest(value)}
    )
    |> Map.merge(rich_drawn(schema, form))
    |> Map.merge(RowConfirmed.drawn(schema, form))
    |> Map.merge(PlainRowText.drawn(schema, form))
  end

  def drawn(_schema, _form), do: %{}

  @doc """
  Whether the post (`seen`, the raw `_bp_seen`) says the page last took
  `stored`, the value of `key` the store holds.
  """
  def known?(seen, key, stored) when is_binary(seen) and is_binary(stored) do
    reported(seen, key) == digest(stored)
  end

  def known?(_seen, _key, _stored), do: false

  @doc "The digest the page last took for this field, if any."
  def reported(seen, key), do: Map.get(seen_oks(seen), RemoteValues.input_name(key))

  @doc """
  Each top-level rich text field of `schema` its Classic editor draws as
  HTML. A field on the block editor (`FieldVocabulary.blocks_field?/1`) has
  no form input: its canvas carries its own revision.
  """
  def rich_keys(%{fields: fields}) when is_list(fields),
    do:
      for(
        %{"name" => key, "type" => "richText"} = field <- fields,
        is_binary(key),
        not Barkpark.PortableDoc.FieldVocabulary.blocks_field?(field),
        do: key
      )

  def rich_keys(_schema), do: []

  # An empty field (nil: never set, or another's removal taken) is drawn as
  # well: the page then says it saw it empty, and a rejoin's post over a
  # store that holds nothing reads as known (#29148 r1 review, F3). Not
  # bound in the comprehension: a nil binding there filters the key out.
  defp rich_drawn(schema, form) do
    for key <- rich_keys(schema),
        drawable?(Map.get(form, key)),
        into: %{},
        do: {RemoteValues.input_name(key), rich_digest(Map.get(form, key))}
  end

  defp drawable?(value), do: is_binary(value) or is_list(value) or is_nil(value)

  # The form holds a top-level rich text as the HTML its editor draws
  # (`Content.Forms`), the store as blocks: one digest for both.
  defp rich_digest(html) when is_binary(html), do: digest(html)
  # A body never set draws "" (`CompositeField.drawn_html(nil)`).
  defp rich_digest(value) when is_list(value) or is_nil(value),
    do: digest(CompositeField.drawn_html(value))

  defp rich_digest(_value), do: nil

  @doc """
  The base a top-level rich text post `name` is read against (`stored`, as
  `RichTextRemote.UnderLock.top/3` reads it), on a socket that mounted as a
  rejoin and has not drawn or confirmed that field itself: `stored` when the
  page's digest (`seen`, the raw `_bp_seen`) is the store's, else `:unknown`
  (`Forms.ObjectRebase` keeps the store's, and the post is held). The hold
  lasts until a Save or Reload: the page's digest does not move until then.
  """
  def rejoin_seen(socket, name, stored, seen) do
    rejoin = socket.assigns[:editor_rt_rejoin] || MapSet.new()

    oks = seen_oks(seen)

    cond do
      not MapSet.member?(rejoin, name) -> stored
      rich_known?(oks, name, stored) -> stored
      # The page never drew the field (added to the schema after it loaded)
      # and the store holds none: its first words are written, as before
      # (#29148 r1 review, F2). A draw the page names that differs is a
      # removal while it was away: kept (`Forms.ObjectRebase`).
      is_nil(stored) and not Map.has_key?(oks, name) -> stored
      true -> :unknown
    end
  end

  defp seen_oks(seen) when is_binary(seen) do
    case Jason.decode(seen) do
      {:ok, %{@key => %{} = oks}} -> oks
      _ -> %{}
    end
  end

  defp seen_oks(_seen), do: %{}

  # Known only by a digest the page holds: the store's digest of a value it
  # does not draw is nil, and an absent (or null) ok must not match it
  # (task-c517e7ac492f9fe7). A nil store has a digest, that of "".
  defp rich_known?(oks, name, stored) do
    case Map.fetch(oks, name) do
      {:ok, ok} when is_binary(ok) -> ok == rich_digest(stored)
      _ -> false
    end
  end

  @doc """
  Another editor's save taken over `before` (`Lifecycle.doc_updated/2`, or
  the pane rebuild of `Lifecycle.document_changed/2`, which reloads the row):
  each top-level rich text it changed is logged as the value a page may
  still show, by its digest (`editor_rt_took`, the last 8 per field).

  A page's autosave sent before the redraw of that frame reached it was
  typed on that value, and the socket now reads the frame's row as what
  the editor shows (`RichTextRemote.UnderLock.top/3`). `page_base/4` gives
  it back (task-a368aa61eb491d9f).
  """
  #
  # An empty field the save filled is logged too, as nil (the page drew
  # ""): its first words sent before the redraw are read against no blocks,
  # not over the save (task-458319d6bec784c8). Not bound in the
  # comprehension: a nil binding there filters the key out.
  def took(socket, %{content: %{} = was}, %{content: %{} = now}) do
    log =
      for key <- rich_keys(socket.assigns[:editor_schema]),
          Map.get(now, key) != Map.get(was, key),
          reduce: socket.assigns[:editor_rt_took] || %{} do
        log ->
          old = Map.get(was, key)
          name = RemoteValues.input_name(key)

          Map.update(
            log,
            name,
            [{rich_digest(old), old}],
            &Enum.take([{rich_digest(old), old} | &1], 8)
          )
      end

    assign(socket, editor_rt_took: log)
  end

  def took(socket, _was, _frame), do: socket

  @doc """
  The base a top-level rich text post `name` is read against on a socket
  that has it drawn (`stored`, the row it last took): the value logged by
  `took/3` whose digest the page reports (`seen`, the raw `_bp_seen`), when
  the page reports one that is not `stored`'s. A digest of anything else (a
  confirm of A's own post not yet taken) reads as before: `stored`.
  """
  def page_base(socket, name, stored, seen) do
    case Map.get(seen_oks(seen), name) do
      nil ->
        stored

      ok ->
        log = Map.get(socket.assigns[:editor_rt_took] || %{}, name, [])

        with false <- ok == rich_digest(stored),
             {_, value} <- List.keyfind(log, ok, 0) do
          value
        else
          _ -> stored
        end
    end
  end

  @doc """
  After A's post was written (`saved`; `socket` before the write; `posted`,
  the post as the page sent it): each top-level rich text read against the
  row the socket held (its `was` in `values`, as
  `RichTextRemote.UnderLock.top/4` gave it) and not held went in. The page
  now shows what A typed, and its next post, sent before the confirm of
  this write lands, still names the digest of `was`. The field's log of
  values the page may still show (`took/3`) becomes that one entry: the
  digest of `was`, read as A's post. Another editor's save taken before the
  confirm then logs the stored value over it as usual, and A's next post is
  read against what A's page shows, not against the other editor's save it
  never drew (#29259 r2 review, D1, D2: B's block was written back). An
  older entry is dropped: a digest of a value another editor's save moved
  the field from, and back to, read A's own words as theirs (#29259 review,
  T6s, T6r, T6aa). A post read against a logged value was merged with that
  save: its log stays, and a stale next post is still read against it.
  """
  def wrote(saved, socket, values, posted \\ %{}) do
    log = saved.assigns[:editor_rt_took] || %{}
    held = saved.assigns[:editor_rt_held] || %{}
    now = stored_content(saved)
    content = stored_content(socket)

    typed =
      for {name, {[key], was, _page}} <- values,
          not is_map_key(held, name),
          was === Map.get(content, key),
          html = Map.get(posted, key),
          is_binary(html),
          into: %{},
          do: {name, [{rich_digest(was), shown(html, was, Map.get(now, key))}]}

    if typed == %{}, do: saved, else: assign(saved, editor_rt_took: Map.merge(log, typed))
  end

  defp stored_content(socket) do
    case Lifecycle.base_doc(socket) do
      %{content: %{} = content} -> content
      _ -> %{}
    end
  end

  # What A's page shows after its post: the post, in the store's shape.
  defp shown(html, _was, stored) when is_binary(stored), do: html

  defp shown(html, was, _stored),
    do: PortableText.from_html(html, if(is_list(was), do: was, else: []))

  @doc """
  At a document's load: a socket that mounted as a rejoin reads each
  top-level rich text against the page's digest (`rejoin_seen/4`); any other
  load draws the wrappers anew, and the page is sent their digests.
  """
  def loaded(socket) do
    socket = assign(socket, editor_rt_old: MapSet.new())

    if socket.assigns[:editor_rejoined?] == true do
      names = Enum.map(rich_keys(socket.assigns[:editor_schema]), &RemoteValues.input_name/1)

      socket
      |> assign(editor_rejoined?: false, editor_rt_rejoin: MapSet.new(names), editor_rt_took: %{})
      |> RejoinForm.loaded()
    else
      socket
      |> RejoinForm.forget()
      |> assign(editor_rt_rejoin: MapSet.new(), editor_rt_took: %{})
      |> push_rich(socket.assigns[:editor_form])
    end
  end

  @doc """
  After a change that may have drawn the top-level rich text wrappers anew
  (a new form generation since `before`): the page shows the form's values.
  """
  def redrawn(socket, before, except \\ []) do
    if socket.assigns[:editor_form_gen] != before.assigns[:editor_form_gen],
      do: push_rich(socket, socket.assigns[:editor_form], except),
      else: socket
  end

  # A held rich text stays in the rejoin set: its wrapper draws A's held
  # words (`RichTextRemote.keep_held`), not the store's, so a redraw caused
  # by another field (B's save of it, a desk paste) does not end the hold
  # (task-7234490778404641). A Save or Reload does.
  # `except`: the names a Save holds as it redraws (`Fields.do_saved/4`).
  # Their hold is put on after the redraw (`RichTextRemote.hold/2`), so the
  # form still has the store's value there, and the page keeps A's words:
  # its digest stays the one A typed on (#29110 r1).
  defp push_rich(socket, form, except \\ [])

  defp push_rich(socket, form, except) when is_map(form) do
    case Map.drop(rich_drawn(socket.assigns[:editor_schema], form), except) do
      oks when oks == %{} ->
        socket

      oks ->
        held = socket.assigns[:editor_rt_held] || %{}

        socket
        |> taken(Enum.reject(Map.keys(oks), &Map.has_key?(held, &1)))
        |> push_event(@event, %{oks: oks})
    end
  end

  defp push_rich(socket, _form, _except), do: socket

  defp taken(socket, names) do
    names = MapSet.new(names)

    assign(socket,
      editor_rt_rejoin:
        MapSet.difference(socket.assigns[:editor_rt_rejoin] || MapSet.new(), names),
      editor_rt_old: MapSet.difference(old_drawn(socket), names)
    )
  end

  @doc """
  The fields a rejoin hold of a top-level rich text paused (`rejoin_seen/4`),
  named by the banner's paused line beside the text fields `TextRejoin` held.
  """
  def paused(socket, rich) when is_map(rich) do
    held = socket.assigns[:editor_rt_held] || %{}
    keys = rich_keys(socket.assigns[:editor_schema])

    mine =
      for {name, {[key], :unknown, _page}} <- rich, Map.has_key?(held, name), do: key

    paused = (socket.assigns[:editor_text_paused] || []) -- keys
    assign(socket, editor_text_paused: Enum.uniq(paused ++ mine))
  end

  def paused(socket, _rich), do: socket

  @doc """
  Tells the page each free-text field in `keys` whose posted value (`posted`,
  the post's doc) the store now holds: the page shows the stored value.
  """
  def confirm(socket, keys, posted) when is_map(posted) do
    doc = socket.assigns[:editor_doc]

    text =
      case doc do
        %{content: content} ->
          Map.put(if(is_map(content), do: content, else: %{}), "title", doc.title)

        _ ->
          %{}
      end

    confirmed =
      for key <- keys,
          mine = RemoteValues.value_at(posted, key),
          is_binary(mine),
          RemoteValues.value_at(text, key) == mine,
          into: %{},
          do: {RemoteValues.input_name(key), mine}

    oks = Map.merge(oks(confirmed), rich_confirmed(socket, text, posted))

    if oks == %{},
      do: socket,
      else: socket |> taken(Map.keys(oks)) |> push_event(@event, %{oks: oks})
  end

  def confirm(socket, _keys, _posted), do: socket

  # A top-level rich text post the store holds as it draws: the page shows
  # the stored value. An empty post the store holds as no value (A's own
  # unset) is confirmed as the empty field it draws: a rejoin's post then
  # reads as made on it, not as over B's removal (#29148 r1 review, F3).
  defp rich_confirmed(socket, stored, posted) do
    for key <- rich_keys(socket.assigns[:editor_schema]),
        html = Map.get(posted, key),
        is_binary(html),
        drawn?(html, Map.get(stored, key)),
        into: %{},
        do: {RemoteValues.input_name(key), rich_digest(Map.get(stored, key))}
  end

  defp drawn?(html, value) when is_list(value),
    do: PortableTextMerge.same_drawn?(PortableText.from_html(html, value), value)

  defp drawn?(html, nil), do: String.trim(html) == ""
  defp drawn?(_html, _value), do: false
end
