defmodule Barkpark.Content.PortableText.TakenOut do
  @moduledoc """
  The custom blocks a person took out of a rich text, as the page says it
  (task-b053fb1c828b5f2c).

  A page that never drew a block posts the same HTML as one where the person
  removed it, and nothing the server holds tells the two apart: its own state
  is ahead of the page before a push lands, behind it after a restart. So the
  proof comes with the post. Once the person changes a text the server drew
  from blocks, `bp-rich-text-editor` puts a mark before its HTML:

      <i data-pt-out="{ed, out, back}"></i>

    * `ed`: this drawing of the editor, a random name;
    * `out`: each box the editor drew that is no longer in it, by `_key`,
      with the words the box showed;
    * `back`: each of those the browser's undo put back.

  `onto/2` takes a stored block out only when `out` names its `_key`, no other
  stored block has that key, the box is not in the HTML, and the box the
  server draws for it now shows the same words. `keep/3` puts back any other
  custom block a marked post lacks. A post with no mark proves nothing.

  The HTML only names a block, so a block taken out is remembered for the
  undo (`around/2`, `now/0`), under the editor that drew it. An editor that
  took a block out once does not take out a block stored under that key since:
  someone put it back.
  """

  alias Barkpark.Content.PortableText

  @open ~s(<i data-pt-out=")
  @close ~s("></i>)
  @key {__MODULE__, :known}

  # The newest are remembered, up to both.
  @max_blocks 200
  @max_bytes 4_000_000

  @doc "`posted` without its mark."
  @spec html(String.t()) :: String.t()
  def html(@open <> rest = posted) do
    case :binary.split(rest, @close) do
      [_mark, html] -> html
      _ -> posted
    end
  end

  def html(posted), do: posted

  @doc "Whether `value`, or any text in it, carries a mark."
  @spec marked?(term()) :: boolean()
  def marked?(@open <> _), do: true
  def marked?(value) when is_list(value), do: Enum.any?(value, &marked?/1)

  def marked?(value) when is_map(value) and not is_struct(value),
    do: Enum.any?(value, fn {_, v} -> marked?(v) end)

  def marked?(_value), do: false

  @doc "`html` with the mark of `posted`, whose text it was made from."
  @spec carry(String.t(), String.t()) :: String.t()
  def carry(html, posted),
    do: binary_part(posted, 0, byte_size(posted) - byte_size(html(posted))) <> html

  @doc "`stored` with what the mark of `posted` proves done to it."
  @spec onto([map()], String.t()) :: [map()]
  def onto(stored, posted) do
    case mark(posted) do
      {:ok, mark} -> stored |> put_back(mark) |> take_out(mark)
      :error -> stored
    end
  end

  @doc """
  `read`, a marked post as read against `stored`, with each custom block of
  `stored` it lacks: `onto/2` left it there, so the person did not take it out.
  """
  @spec keep([map()], [map()], String.t()) :: [map()]
  def keep(read, stored, posted) do
    case mark(posted) do
      {:ok, _mark} ->
        held = MapSet.new(read, & &1["_key"])

        stored
        |> Enum.with_index()
        |> Enum.reject(fn {block, _} -> text?(block) or MapSet.member?(held, block["_key"]) end)
        |> Enum.reduce(read, fn {block, i}, read ->
          insert(read, block, stored |> Enum.take(i) |> keys())
        end)

      :error ->
        read
    end
  end

  @doc "Runs `fun` with the blocks in `known` (from `now/0`) remembered."
  @spec around(list(), (-> result)) :: result when result: term()
  def around(known, fun) do
    before = Process.put(@key, {known, %{}})

    try do
      fun.()
    after
      if before, do: Process.put(@key, before), else: Process.delete(@key)
    end
  end

  @doc "What to remember once the post this `around/2` read is stored."
  @spec now() :: list()
  def now do
    {known, changed} = Process.get(@key, {[], %{}})
    out = for {id, {_block, _before} = taken} <- changed, do: {id, taken}
    trim(out ++ Enum.reject(known, fn {id, _} -> is_map_key(changed, id) end))
  end

  defp trim(known) do
    known
    |> Enum.take(@max_blocks)
    |> Enum.reduce_while({[], 0}, fn entry, {kept, bytes} ->
      bytes = bytes + :erlang.external_size(entry)
      if bytes > @max_bytes, do: {:halt, {kept, bytes}}, else: {:cont, {[entry | kept], bytes}}
    end)
    |> elem(0)
    |> Enum.reverse()
  end

  # In the order the page shows them, each after what it stood after.
  defp put_back(stored, mark) do
    Enum.reduce(mark.boxes, stored, fn key, stored ->
      with true <- key in mark.back,
           {block, before} <- known({mark.ed, key}),
           false <- key in keys(stored) do
        note({mark.ed, key}, :back)
        insert(stored, block, before ++ Enum.take_while(mark.boxes, &(&1 != key)))
      else
        _ -> stored
      end
    end)
  end

  defp take_out(stored, mark) do
    gone =
      for {key, words} <- mark.out,
          key not in mark.boxes,
          known({mark.ed, key}) == nil,
          [block] <- [Enum.filter(stored, &(&1["_key"] == key))],
          not text?(block),
          lines(PortableText.box_words(block)) == words do
        note({mark.ed, key}, {block, stored |> Enum.take_while(&(&1 != block)) |> keys()})
        key
      end

    if gone == [], do: stored, else: Enum.reject(stored, &(&1["_key"] in gone))
  end

  # After the last block of `read` that has one of the keys `before`.
  defp insert(read, block, before) do
    before = MapSet.new(before)

    at =
      read
      |> Enum.with_index(1)
      |> Enum.reduce(0, fn {b, i}, at -> if MapSet.member?(before, b["_key"]), do: i, else: at end)

    List.insert_at(read, at, block)
  end

  defp keys(blocks), do: for(%{"_key" => k} when is_binary(k) <- blocks, do: k)

  defp text?(block), do: block["_type"] == "block"

  defp known(id) do
    {known, _changed} = Process.get(@key, {[], %{}})

    case List.keyfind(known, id, 0) do
      {_id, taken} -> taken
      nil -> nil
    end
  end

  defp note(id, what) do
    case Process.get(@key) do
      {known, changed} -> Process.put(@key, {known, Map.put(changed, id, what)})
      nil -> :ok
    end
  end

  defp mark(@open <> rest) do
    with [json, html] <- :binary.split(rest, @close),
         {:ok, %{"ed" => ed, "out" => %{} = out, "back" => back}}
         when is_binary(ed) and byte_size(ed) <= 64 and is_list(back) <-
           json |> unescape() |> Jason.decode() do
      {:ok, %{ed: ed, out: out, back: back, boxes: boxes(html)}}
    else
      _ -> :error
    end
  end

  defp mark(_posted), do: :error

  # The keys of the boxes in the HTML, in order. Words that spell the
  # attribute read as a box too, which only keeps a block.
  defp boxes(html) do
    for [_, key] <- Regex.scan(~r/\sdata-pt-block="([^"]*)"/, html), do: unescape(key)
  end

  defp unescape(text) do
    text
    |> String.replace("&quot;", "\"")
    |> String.replace("&lt;", "<")
    |> String.replace("&gt;", ">")
    |> String.replace("&nbsp;", "\u00A0")
    |> String.replace("&amp;", "&")
  end

  # A page's HTML has no carriage return.
  defp lines(words), do: String.replace(words, ["\r\n", "\r"], "\n")
end
