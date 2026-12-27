defmodule Barkpark.Content.Validation.ReadableFindings do
  @moduledoc """
  The findings of a refused publish that its caller may see.

  A publish checks the whole stored draft, so it can find an error in a field
  the caller's own read leaves out. Such a finding is dropped: its path, code
  and params would say more about the field than a read does.

  Whether a field is left out is asked of `Envelope.redact/4` itself, on the
  draft's content, so this follows the same rules as a read (private, owner
  only, `readable_by`, encrypted, at any depth, by an item's own type).
  """

  alias Barkpark.Content.{Document, Envelope, Validation}

  @doc "`findings`, in order, without those at a field `caller` may not read."
  @spec filter([Validation.finding()], Document.t(), map() | nil, term()) ::
          [Validation.finding()]
  def filter([], _draft, _schema, _caller), do: []

  def filter(findings, %Document{} = draft, schema, caller) do
    located = Enum.map(findings, &{&1, segments(&1)})

    # The title is a column, and a missing field has no key to redact: both are
    # put in first, so each finding's field is there for the redaction to drop.
    probe = Map.put(draft.content || %{}, "title", draft.title)

    read =
      located
      |> Enum.reduce(probe, fn {_finding, path}, acc -> place(acc, path) end)
      |> Envelope.redact(schema, caller, draft.owner_id)

    for {finding, path} <- located, kept?(read, path), do: finding
  end

  # A JSON schema rule sits on one field and names the spot inside it in params.
  defp segments(%{path: path, code: :json_schema, params: %{path: "#" <> inner}}),
    do: String.split(path <> inner, "/", trim: true)

  defp segments(%{path: path}), do: String.split(path, "/", trim: true)

  defp place(node, []), do: node

  # A rich text value may wrap its blocks (`{"blocks": [...]}`); a finding's
  # path counts the blocks either way.
  defp place(%{"blocks" => blocks} = map, [key | _] = path)
       when is_list(blocks) and not is_map_key(map, key),
       do: if(index(key), do: %{map | "blocks" => place(blocks, path)}, else: put(map, path))

  defp place(%{} = map, path), do: put(map, path)

  defp place(list, [key | rest]) when is_list(list) do
    case index(key) do
      nil -> list
      i -> List.update_at(list, i, &place(&1, rest))
    end
  end

  # Nothing here to go into (an unset object, an image stored as its address):
  # the declared field is still there to be judged. `read` is never sent on.
  defp place(_leaf, path), do: put(%{}, path)

  defp put(map, [key | rest]), do: Map.put(map, key, place(Map.get(map, key), rest))

  defp kept?(_node, []), do: true

  defp kept?(%{} = map, [key | rest] = path) do
    case map do
      %{^key => value} -> kept?(value, rest)
      %{"blocks" => blocks} when is_list(blocks) -> index(key) != nil and kept?(blocks, path)
      _ -> false
    end
  end

  defp kept?(list, [key | rest]) when is_list(list) do
    case index(key) do
      nil -> true
      i -> kept?(Enum.at(list, i), rest)
    end
  end

  defp kept?(_leaf, _path), do: false

  defp index(key) do
    case Integer.parse(key) do
      {i, ""} when i >= 0 -> i
      _ -> nil
    end
  end
end
