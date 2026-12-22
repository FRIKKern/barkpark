defmodule Barkpark.Content.Validation.ReadableFindings do
  @moduledoc """
  The findings of a refused publish that its caller may see.

  A publish checks the whole stored draft, so it can find an error in a field
  the caller's own read leaves out. Such a finding is dropped: its path, code
  and params would say more about the field than a read does.

  Whether a field is left out is asked of `Envelope.redact/4` itself, on the
  draft's content, so this follows the same rules as a read (private, owner
  only, `readable_by`, at any depth, by an item's own type). A read drops an
  encrypted field by its sealed value; a finding can sit at one that is unset or
  not sealed yet, so here a field marked `encrypted` counts as private.

  A cross-field rule's finding names every field of the rule, so it is kept only
  when the caller may read them all.
  """

  alias Barkpark.Content.{Document, Envelope, Validation}

  @doc "`findings`, in order, without those at a field `caller` may not read."
  @spec filter([Validation.finding()], Document.t(), map() | nil, term()) ::
          [Validation.finding()]
  def filter([], _draft, _schema, _caller), do: []

  def filter(findings, %Document{} = draft, schema, caller) do
    located = Enum.map(findings, &{&1, paths(&1)})

    # The title is a column, and a missing field has no key to redact: both are
    # put in first, so each finding's field is there for the redaction to drop.
    probe = Map.put(draft.content || %{}, "title", draft.title)

    read =
      located
      |> Enum.flat_map(fn {_finding, paths} -> paths end)
      |> Enum.reduce(probe, &place(&2, &1))
      |> Envelope.redact(encrypted_as_private(schema), caller, draft.owner_id)

    for {finding, paths} <- located, Enum.all?(paths, &kept?(read, &1)), do: finding
  end

  @doc """
  The write door's schema outcome with a direct publish's findings filtered.

  On a dataset that enforces its schema, a direct publish (`:build_only`) is
  refused by the write door, before `Lifecycle` sees it. The errors by field and
  every other write's outcome pass through as they are.
  """
  def on_direct_publish({:error, _, _, _} = outcome, schema, attrs, true, {prev, opts}) do
    if Keyword.get(opts, :build_only, false) do
      {:error, errors, findings, warnings} = outcome

      draft = %Document{
        title: attr(attrs, "title", :title),
        content: attr(attrs, "content", :content),
        # The owner the built row gets (`Writer`'s `keep_row_owner/3`).
        owner_id: if(prev, do: prev.owner_id, else: attr(attrs, "owner_id", :owner_id))
      }

      {:error, errors, filter(findings, draft, schema, opts[:caller_context]), warnings}
    else
      outcome
    end
  end

  def on_direct_publish(outcome, _schema, _attrs, _enforce?, _write), do: outcome

  defp attr(attrs, key, atom), do: Map.get(attrs, key) || Map.get(attrs, atom)

  # The fields a finding names, each as its path from the top.
  #
  # A JSON schema rule sits on one field and names the spot inside it in params.
  defp paths(%{path: path, code: :json_schema, params: %{path: "#" <> inner}}),
    do: [segments(path <> inner)]

  # A cross-field rule's path is the document's or an item's, then its first
  # field; its other fields sit beside that one.
  defp paths(%{path: path, code: :cross_validation, params: %{fields: [first | _] = fields}}) do
    at = path |> String.replace_suffix("/" <> first, "") |> segments()
    Enum.map(fields, &(at ++ String.split(&1, ".", trim: true)))
  end

  defp paths(%{path: path}), do: [segments(path)]

  defp segments(path), do: String.split(path, "/", trim: true)

  defp encrypted_as_private(%{fields: fields}) when is_list(fields),
    do: %{"fields" => sealed(fields)}

  defp encrypted_as_private(%{"fields" => fields}) when is_list(fields),
    do: %{"fields" => sealed(fields)}

  defp encrypted_as_private(schema), do: schema

  defp sealed(list) when is_list(list), do: Enum.map(list, &sealed/1)

  defp sealed(%{} = field) do
    field = Map.new(field, fn {key, value} -> {key, sealed(value)} end)

    # An array whose items are encrypted holds nothing the caller can read.
    if encrypted?(field) or field |> Map.get("of") |> List.wrap() |> Enum.any?(&encrypted?/1),
      do: Map.merge(field, %{"private" => true, "readable_by" => []}),
      else: field
  end

  defp sealed(value), do: value

  defp encrypted?(%{"encrypted" => flag}), do: flag in [true, "true"]
  defp encrypted?(_field), do: false

  defp place(node, []), do: node

  # A rich text value may wrap its blocks (`{"blocks": [...]}`); a finding's
  # path counts the blocks either way.
  defp place(%{"blocks" => blocks} = map, [key | _] = path)
       when is_list(blocks) and not is_map_key(map, key),
       do: if(index(key), do: %{map | "blocks" => place(blocks, path)}, else: put(map, path))

  defp place(%{} = map, path), do: put(map, path)

  # A field named without an index is that field of every item, as a cross-field
  # rule's dotted path reads it.
  defp place(list, [key | rest] = path) when is_list(list) do
    case index(key) do
      nil -> Enum.map(list, &place(&1, path))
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

  defp kept?(list, [key | rest] = path) when is_list(list) do
    case index(key) do
      nil -> Enum.all?(list, &kept?(&1, path))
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
