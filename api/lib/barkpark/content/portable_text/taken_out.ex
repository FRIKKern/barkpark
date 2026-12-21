defmodule Barkpark.Content.PortableText.TakenOut do
  @moduledoc """
  The blocks a page's own saves took out of a rich text, for one read of its
  HTML (task-b053fb1c828b5f2c).

  The editor's HTML only names a custom block by its `_key`; the block itself
  is taken from the stored value. Once a removal is stored, the browser's undo
  puts the box back in the editor, and the stored value no longer holds the
  block it names. Inside `around/2`, `PortableText.from_html/3` also looks
  among `blocks`: the block comes back as it was stored. The Studio keeps them
  per document (`RichTextRemote.TakenOutBlocks`). Nothing outlives the call.
  """

  @key {__MODULE__, :blocks}

  @doc "Runs `fun` with `blocks` known to every `PortableText.from_html/3` in it."
  @spec around([map()], (-> result)) :: result when result: term()
  def around([], fun), do: fun.()

  def around(blocks, fun) when is_list(blocks) do
    before = Process.put(@key, blocks)

    try do
      fun.()
    after
      if before, do: Process.put(@key, before), else: Process.delete(@key)
    end
  end

  @doc "The blocks of the `around/2` this runs in, else `[]`."
  @spec blocks() :: [map()]
  def blocks, do: Process.get(@key, [])
end
