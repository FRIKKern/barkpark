defmodule Barkpark.Content.Writer.CopySource do
  @moduledoc false
  # What `Writer.clone_document/4` takes from its source: the copy's title and
  # its content.

  alias Barkpark.Content.Encryption
  alias Barkpark.Content.Papers.TitleIntent

  def read(doc, type, dataset, suffix) do
    {src_title, new_title} = copy_title(TitleIntent.source_title(doc, type), suffix)
    {new_title, doc |> clone_content(type, dataset) |> retitle_copy(src_title, new_title)}
  end

  defp copy_title(title, nil) do
    src = title || "Untitled"
    {src, "#{src} (copy)"}
  end

  defp copy_title(title, suffix) when is_binary(suffix) do
    case title && String.trim(title) do
      blank when blank in [nil, "", "Untitled"] -> {title, nil}
      _ -> {title, title <> suffix}
    end
  end

  # The copy's own title source must carry the copy's title. The row's title is
  # re-derived from `content["title"]` on the next write, and a block write
  # projects `content["title"]` from the stored block list (a field block bound
  # to `title`, or a paper's locked title block), so a copy whose content still said the source
  # title reverted to it on its first edit, and the desk showed two documents
  # with the same name (task-970a40d1a252e649). Only a value that still equals the
  # source title is changed.
  # An untitled copy (a :title_suffix caller) keeps the source's own empty
  # title source untouched: there is no copy title to write into it.
  defp retitle_copy(content, _src_title, nil), do: content

  defp retitle_copy(%{} = content, src_title, new_title) do
    content
    |> then(fn c ->
      if Map.get(c, "title") == src_title, do: Map.put(c, "title", new_title), else: c
    end)
    |> then(fn c ->
      case Map.get(c, "blocks") do
        blocks when is_list(blocks) ->
          Map.put(c, "blocks", Enum.map(blocks, &retitle_block(&1, src_title, new_title)))

        _ ->
          c
      end
    end)
  end

  defp retitle_copy(content, _src_title, _new_title), do: content

  defp retitle_block(%{"role" => "title", "text" => text} = block, src_title, new_title)
       when text == src_title,
       do: Map.put(block, "text", new_title)

  # A document's stored Beta block list binds the title field with its own
  # value, which projects back onto content["title"] on the next block write.
  defp retitle_block(%{"fieldName" => "title", "value" => value} = block, src_title, new_title)
       when value == src_title,
       do: Map.put(block, "value", new_title)

  defp retitle_block(block, _src_title, _new_title), do: block

  # A sealed field is bound to its document (owner ruling #18 bind half), so a
  # copy written under a new id would be refused. Open the source's sealed
  # values; the create seals them again for the copy. A value that does not
  # open is left as it is and the create's own check refuses it.
  defp clone_content(doc, type, dataset) do
    content = Map.get(doc, :content) || %{}

    case {Map.get(doc, :doc_id), content} do
      {src_id, %{} = content} when is_binary(src_id) ->
        case Encryption.unseal_for_copy(
               content,
               type,
               dataset,
               Map.get(doc, :workspace_id),
               src_id
             ) do
          {:ok, plain} -> plain
          :error -> content
        end

      _ ->
        content
    end
  end
end
