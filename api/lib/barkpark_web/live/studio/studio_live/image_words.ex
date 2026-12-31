defmodule BarkparkWeb.Studio.StudioLive.ImageWords do
  @moduledoc """
  Two editors on one image: each keeps the part they changed, and the one
  whose words were left out is told.

  The page posts a top-level image as one value. What it changed is read
  against what the page showed: the value its picker was drawn with
  (`_bp_drawn`), or the page's own last saved post from the same drawing
  (`_bp_drawn_at`). `onto/3` puts only those changes on the image this tab
  last saw stored, and the save does the same with what the store holds by
  then (`Forms.ObjectRebase`). Without the first, a post that left the page
  before another editor's save was drawn read as a change of their part too.
  An image not saved is posted whole: its picker can be drawn from the form,
  so what the page showed was never stored (`unsaved/1`).

  `landed/5` draws the picker again where the store now shows another image
  than the page posted, but not where the page's change was left out and is
  still to be posted (`waiting/3`). It tells this editor of their words for a
  picture another editor replaced, and the document's other tabs of words this
  save wrote over; the tab that saved those words says so (`written_over/2`).
  """
  use Gettext, backend: BarkparkWeb.Gettext

  import Phoenix.Component, only: [assign: 2, assign: 3]
  import Phoenix.LiveView, only: [put_flash: 3]

  alias Barkpark.Content.Forms
  alias Barkpark.Content.Forms.ImageMerge
  alias BarkparkWeb.Components.FieldInputs
  alias BarkparkWeb.Studio.StudioLive.{DocTopic, PostIdentity, RefusedSave}

  @doc "Before a page's post is read: what the page showed in each image it posts."
  def drawn(socket, %{"_bp_drawn" => %{} = drawn} = params) do
    at = drawing(params)
    posts = mine(socket, :editor_image_posts)
    whole = Enum.filter(images(socket), &(&1 in unsaved(socket)))

    bases =
      for name <- images(socket) -- whole,
          value = drawn[name],
          is_binary(value),
          into: %{} do
        case posts[name] do
          {posted, posted_at} -> {name, if(posted_at == at[name], do: posted, else: value)}
          nil -> {name, value}
        end
      end

    socket |> start(bases, whole) |> assign(:editor_image_redrawn, redrawn(socket, at))
  end

  def drawn(socket, _params), do: start(socket, %{}, [])

  # The images this post sends from an earlier drawing than the page gets now,
  # with the value the new drawing shows.
  defp redrawn(socket, at) do
    {form_gen, gens} = {socket.assigns[:editor_form_gen], socket.assigns[:editor_pick_gens]}
    form = socket.assigns[:editor_form] || %{}

    earlier =
      for name <- images(socket),
          at[name] not in [nil, FieldInputs.pick_drawing(form_gen, gens, name)],
          into: %{},
          do: {name, form[name]}

    Forms.coerce_params(earlier, socket.assigns[:editor_schema])
  end

  defp start(socket, bases, whole) do
    assign(socket,
      editor_image_bases: bases,
      editor_image_whole: whole,
      editor_image_redrawn: %{},
      editor_image_landed: [],
      editor_image_told: false
    )
  end

  # The images the form keeps because the store refused them.
  defp unsaved(socket),
    do: Enum.to_list(socket.assigns[:editor_unsaved_keys] || []) ++ RefusedSave.keys(socket)

  @doc """
  After it: each image that was in what was saved is what the page shows, on
  that drawing. A save the store refused lands without the refused image
  (`RefusedSave`), and is "Saved" all the same.
  """
  def posted(socket, params, at) do
    at = if is_map(at), do: at, else: %{}

    posts =
      for name <- socket.assigns[:editor_image_landed] || [],
          value = params["doc"][name],
          is_binary(value),
          into: mine(socket, :editor_image_posts),
          do: {name, {value, at[name]}}

    assign(socket,
      editor_image_bases: %{},
      editor_image_whole: [],
      editor_image_redrawn: %{},
      editor_image_posts: {PostIdentity.of(socket), posts}
    )
  end

  @doc "`params` with only the page's own changes of each image, on `doc`'s."
  def onto(params, socket, doc) do
    target = List.wrap(socket.assigns[:editor_post_target])
    redrawn = socket.assigns[:editor_image_redrawn] || %{}

    Enum.reduce(bases(socket), params, fn {name, base}, acc ->
      stored = content(doc)[name]

      case acc do
        %{^name => %{} = image} ->
          cond do
            not ImageMerge.same?(image, base) ->
              Map.put(acc, name, ImageMerge.merge(image, base, stored))

            # Put there again by hand: this editor's choice, as posted. From
            # an earlier drawing it is the post they made there, sent again.
            name in target and not is_map_key(redrawn, name) ->
              acc

            is_nil(stored) ->
              Map.delete(acc, name)

            true ->
              Map.put(acc, name, stored)
          end

        _ ->
          acc
      end
    end)
  end

  @doc "The top-level fields that hold an image, for the save to report what it landed over."
  def fields(socket),
    do: for(%{"name" => name} = field <- schema(socket), image?(field), do: name)

  defp image?(%{"type" => "image"}), do: true
  defp image?(%{"fields" => fields}) when is_list(fields), do: Enum.any?(fields, &image?/1)
  defp image?(%{"of" => of}), do: of |> List.wrap() |> Enum.any?(&image?/1)
  defp image?(_field), do: false

  @doc """
  After a write that landed or changed nothing. `shown` is the post as the
  page sent it, `params` as `onto/3` gave it, `doc` the row it was read
  against, `over` what the write landed over and `stored` what is stored now.
  Where nothing was written, both are the newest version this tab has seen:
  `doc` is this tab's own row, which can hold an older image than the page.
  """
  def landed(socket, {shown, params}, doc, over, stored) do
    seen = content(doc)
    whole = for name <- socket.assigns[:editor_image_whole] || [], do: {name, seen[name]}
    bases = Enum.concat(bases(socket), whole)

    page =
      for {name, base} <- bases, is_map(shown[name]), do: {[name], shown[name], base, seen[name]}

    waiting = waiting(page, params, over)
    landed = for name <- images(socket), is_map_key(shown, name), do: name

    # An image left out of the write has no other step to tell of what the
    # write landed over: a picture another editor put there.
    shown_steps =
      for {[name] = at, posted, base, was} <- page,
          name not in waiting,
          do: {at, posted, base, if(is_map_key(params, name), do: was, else: over[name])}

    steps = shown_steps ++ ImageMerge.each(schema(socket), params, seen, over)

    images =
      for {[name], posted, _base, was} <- page, is_map(stored[name]) do
        {name, posted, left(Map.get(params, name, was), was, over[name])}
      end

    socket
    |> assign(:editor_image_landed, landed -- waiting)
    |> redraw(images, waiting, stored)
    |> own(words(steps, fn {mine, base, _theirs} -> ImageMerge.changed(mine, base) end))
    |> tell_mine(words(steps, fn {m, b, t} -> ImageMerge.dropped(m, b, t) end))
    |> tell_theirs(words(steps, fn {m, b, t} -> ImageMerge.lost(m, b, t) end))
  end

  # The images the page changed and this save left out: put back to a value
  # saved before, in a save of another field (`PostBases`). The page still
  # shows the change and posts it next, so it is not saved yet, and a new
  # drawing would drop it unsent. Not where another editor replaced the
  # picture its words were for: that is told now, and theirs is drawn.
  defp waiting(page, params, over) do
    for {[name], posted, base, _was} <- page,
        not is_map_key(params, name),
        not ImageMerge.same?(posted, base),
        ImageMerge.dropped(posted, base, over[name]) == [],
        do: name
  end

  defp words(steps, fun) do
    for {path, mine, base, theirs} <- steps,
        {part, text} <- fun.({mine, base, theirs}),
        uniq: true,
        do: {path ++ part, text}
  end

  # The image a post leaves in the field: theirs, where it changed nothing.
  defp left(was, was, over), do: over
  defp left(mine, was, over), do: ImageMerge.merge(mine, was, over)

  # `images`: `{name, what the page posted, what the field holds now}`. The
  # picker keeps the value it was drawn with: a new drawing shows theirs. The
  # form takes it too, also where the page shows it already: the next press in
  # a list posts the whole form, and would write an older image over theirs.
  # One in `waiting` changes in the form alone, and one the new drawing shows
  # already is not drawn once more, over what is typed there by now.
  defp redraw(socket, images, waiting, stored) do
    form = socket.assigns[:editor_form] || %{}
    held = Map.take(form, for({name, _posted, _now} <- images, do: name))
    held = Forms.coerce_params(held, socket.assigns[:editor_schema])

    redrawn = socket.assigns[:editor_image_redrawn] || %{}

    old =
      for {name, posted, now} <- images,
          name not in waiting and not ImageMerge.same?(posted, now),
          not (is_map_key(redrawn, name) and ImageMerge.same?(redrawn[name], now)),
          do: name

    moved =
      for {name, _posted, now} <- images,
          name in old or not ImageMerge.same?(held[name], now),
          into: %{},
          do: {name, stored[name]}

    gens =
      Enum.reduce(old, socket.assigns[:editor_pick_gens] || %{}, fn name, gens ->
        Map.update(gens, name, 1, &(&1 + 1))
      end)

    if moved == %{},
      do: socket,
      else: assign(socket, editor_form: Map.merge(form, moved), editor_pick_gens: gens)
  end

  # The words this tab saved, by their place: only their own tab is told.
  defp own(socket, []), do: socket

  defp own(socket, words) do
    kept = Map.merge(mine(socket, :editor_image_own), Map.new(words))
    assign(socket, :editor_image_own, {PostIdentity.of(socket), kept})
  end

  @doc "Whether this post left out words of its editor's: \"Saved\" is not said over that."
  def told?(socket), do: socket.assigns[:editor_image_told] == true

  defp tell_mine(socket, []), do: socket

  defp tell_mine(socket, words) do
    socket
    |> assign(:editor_image_told, true)
    |> put_flash(
      :info,
      gettext(
        "Another editor chose a new picture for %{field}. Your words were for the old one and are not saved: %{words}",
        field: title(socket, words),
        words: quoted(words)
      )
    )
  end

  defp tell_theirs(socket, []), do: socket

  defp tell_theirs(socket, words) do
    if topic = DocTopic.of(socket.assigns),
      do:
        Phoenix.PubSub.broadcast_from(
          Barkpark.PubSub,
          self(),
          topic,
          {:image_words_over, words}
        )

    socket
  end

  @doc "Another tab saved over `words`: said here for the ones this tab wrote."
  def written_over(words, socket) do
    own = mine(socket, :editor_image_own)

    case Enum.filter(words, fn {place, text} -> Map.get(own, place) == text end) do
      [] ->
        socket

      gone ->
        kept = Map.drop(own, Enum.map(gone, &elem(&1, 0)))

        socket
        |> assign(:editor_image_own, {PostIdentity.of(socket), kept})
        |> put_flash(
          :info,
          gettext("Another editor saved over your words in %{field}: %{words}",
            field: title(socket, gone),
            words: quoted(gone)
          )
        )
    end
  end

  defp quoted(words), do: Enum.map_join(words, " · ", &elem(&1, 1))

  defp title(socket, [{[name | _], _text} | _]) do
    Enum.find_value(schema(socket), name, fn field ->
      if field["name"] == name, do: field["title"]
    end)
  end

  # What the page showed, read as the save reads a posted image.
  defp bases(socket) do
    (socket.assigns[:editor_image_bases] || %{})
    |> Forms.coerce_params(socket.assigns[:editor_schema])
  end

  defp images(socket),
    do: for(%{"type" => "image", "name" => name} when is_binary(name) <- schema(socket), do: name)

  defp drawing(%{"_bp_drawn_at" => %{} = at}), do: at
  defp drawing(_params), do: %{}

  # Kept for the open document alone.
  defp mine(socket, key) do
    doc = PostIdentity.of(socket)

    case socket.assigns[key] do
      {^doc, %{} = kept} -> kept
      _ -> %{}
    end
  end

  defp content(%{content: %{} = content}), do: content
  defp content(_doc), do: %{}

  defp schema(socket) do
    case socket.assigns[:editor_schema] do
      %{fields: fields} when is_list(fields) -> fields
      _ -> []
    end
  end
end
