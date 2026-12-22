defmodule Barkpark.Content.PortableText.Place do
  @moduledoc """
  Which annotation, inline object or custom block a dialog is for, in a Portable
  Text value where several can have one `_key` (task-0d92fbfe339e82d6).

  A `_key` is unique in its own paragraph only. Studio's dialog knew what it had
  opened by that key alone: it showed the first one's fields, and Save wrote all
  of them. Here one is known by its paragraph too. Nothing is guessed: when it
  cannot be known which one is meant, the answer is `:unsure`, and when it is no
  longer in the text, `:gone`.
  """

  alias Barkpark.Content.PortableText

  @typedoc "One of them: the index of its block, that block's `_key`, and itself."
  @type entry :: {non_neg_integer(), term(), map()}

  @typedoc """
  What a dialog remembers: the `_key` and the value it opened, the `_key` of the
  paragraph (nil when another block has that too), and whether it was the only one
  with its key.
  """
  @type t :: %{kind: atom(), key: String.t(), paragraph: term(), only: boolean(), value: map()}

  @doc "Every annotation (`:annotation`), inline object (`:inline`) or custom block (`:block`) with this `_key`."
  @spec all([map()], atom(), String.t()) :: [entry()]
  def all(blocks, kind, key) when is_list(blocks) do
    for {%{} = block, i} <- Enum.with_index(blocks),
        value <- held(block, kind),
        match?(%{"_key" => ^key}, value),
        do: {i, block["_key"], value}
  end

  defp held(%{"_type" => "block", "markDefs" => defs}, :annotation) when is_list(defs), do: defs

  defp held(%{"_type" => "block", "children" => children}, :inline) when is_list(children),
    do: Enum.filter(children, &match?(%{"_type" => t} when t != "span", &1))

  defp held(%{"_type" => type} = block, :block) when type != "block", do: [block]
  defp held(_block, _kind), do: []

  @doc """
  The one the editor pressed: the only one with the key, or, when the page shows
  the key in several places, the one drawn at byte `here` of `html`, the text it
  posted with the press. `blocks` is that text as stored, `opts` those of
  `PortableText.from_html/3`.
  """
  @spec pressed([map()], atom(), String.t(), term(), term(), keyword()) ::
          {:ok, t()} | :gone | :unsure
  def pressed(blocks, kind, key, html, here, opts) do
    case all(blocks, kind, key) do
      [] ->
        :gone

      [entry] when is_nil(here) ->
        {:ok, place(blocks, kind, key, entry, true)}

      # The page shows several and the text has one: they are not the same text.
      [_one] ->
        :unsure

      _several ->
        with {:ok, {_i, _paragraph, value} = entry} <-
               drawn_at(blocks, kind, key, html, here, opts),
             place = place(blocks, kind, key, entry, false),
             {:ok, {_, _, ^value}} <- find(blocks, place) do
          {:ok, place}
        else
          _ -> :unsure
        end
    end
  end

  defp place(blocks, kind, key, {_i, paragraph, value}, only) do
    alone? = Enum.count(blocks, &(is_map(&1) and &1["_key"] == paragraph)) == 1
    paragraph = if is_binary(paragraph) and paragraph != "" and alone?, do: paragraph
    %{kind: kind, key: key, paragraph: paragraph, only: only, value: value}
  end

  # The text is read once more with a word of our own put in just before what was
  # pressed: the block with that word is the one it is in. A custom block stands
  # by itself, so there the word makes a block of its own, right before it.
  defp drawn_at(blocks, kind, key, html, here, opts)
       when is_binary(html) and is_integer(here) and here >= 0 and here < byte_size(html) do
    word = "bphere" <> Base.encode16(:crypto.strong_rand_bytes(12), case: :lower)
    <<before::binary-size(here), rest::binary>> = html

    with "<" <> _ <- rest,
         read = PortableText.from_html(html, blocks, opts),
         marked = PortableText.from_html(before <> word <> rest, blocks, opts),
         i when is_integer(i) <- Enum.find_index(marked, &has_word?(&1, word)),
         true <- length(marked) == length(read) + if(kind == :block, do: 1, else: 0),
         true <- length(read) == length(blocks) and same?(Enum.at(read, i), Enum.at(blocks, i)),
         [entry] <- Enum.filter(all(blocks, kind, key), &(elem(&1, 0) == i)) do
      {:ok, entry}
    else
      _ -> :unsure
    end
  end

  defp drawn_at(_blocks, _kind, _key, _html, _here, _opts), do: :unsure

  # A block as read is the stored one, but for a `_key` another block has too,
  # which a reading gives the second one anew.
  defp same?(%{} = read, %{} = stored), do: Map.delete(read, "_key") == Map.delete(stored, "_key")
  defp same?(_read, _stored), do: false

  defp has_word?(%{"children" => children}, word) when is_list(children),
    do: Enum.any?(children, &(is_binary(&1["text"]) and String.contains?(&1["text"], word)))

  defp has_word?(_block, _word), do: false

  @doc """
  Where it is now, in a text that may have been changed since: in the paragraph
  with the same `_key`. Where that says nothing, it is what was opened, unchanged,
  when that is in one paragraph only.
  """
  @spec find([map()], t()) :: {:ok, entry()} | :gone | :unsure
  def find(blocks, %{kind: kind, key: key, paragraph: paragraph, value: value} = place) do
    all = all(blocks, kind, key)
    here = if paragraph, do: Enum.filter(all, fn {_i, k, _v} -> k == paragraph end), else: all
    same = Enum.filter(here, fn {_i, _k, v} -> v == value end)

    case {here, same} do
      {[entry], _} when is_binary(paragraph) -> {:ok, entry}
      {_, [entry]} -> alone(entry, all)
      {[], _} -> moved(all, place)
      {_, []} -> if place.only and length(all) == 1, do: {:ok, hd(all)}, else: :gone
      _ -> :unsure
    end
  end

  # Its paragraph has another key now, or is taken out. It is the same one when it
  # was the only one and is so still, unchanged.
  defp moved([{_i, _k, value} = entry], %{only: true, value: value}), do: {:ok, entry}
  defp moved(_all, _place), do: :gone

  # Two of one key in one paragraph: its words do not say which one they carry.
  defp alone({i, _k, _v} = entry, all),
    do: if(Enum.count(all, &(elem(&1, 0) == i)) == 1, do: {:ok, entry}, else: :unsure)

  @doc "`blocks` with this one replaced. Every other block is as it was."
  @spec put([map()], entry(), t(), map()) :: [map()]
  def put(blocks, {i, _paragraph, old}, %{kind: kind}, value) do
    List.update_at(blocks, i, fn block ->
      case kind do
        :block -> value
        :annotation -> replace(block, "markDefs", old, value)
        :inline -> replace(block, "children", old, value)
      end
    end)
  end

  defp replace(block, name, old, value),
    do: Map.update!(block, name, &Enum.map(&1, fn v -> if v == old, do: value, else: v end))

  @doc "`blocks` with this annotation taken off its words, which stay."
  @spec drop([map()], entry()) :: [map()]
  def drop(blocks, {i, _paragraph, %{"_key" => key}}) do
    List.update_at(blocks, i, fn block -> hd(PortableText.drop_def([block], key)) end)
  end
end
