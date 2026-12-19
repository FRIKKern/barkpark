defmodule Barkpark.PortableDoc.FromMarkdown.Fence do
  @moduledoc """
  The ` ```portabledoc ` fence of `Barkpark.PortableDoc.FromMarkdown`: a JSON
  array of PortableDoc blocks, spliced into the import when it is

    * 1 to 50 blocks,
    * every block, nested ones included (a list item's `children`, a callout's
      `slots`), of an allowed display type: never fields, forms, embeds or
      other bound blocks, whose renderers assume editor- or resolver-provided
      invariants,
    * valid by `Barkpark.PortableDoc.Validate` as the blocks of a doc, which
      also caps how deep any value nests (`Validate.max_value_depth/0`, counted
      inside the doc's `%{"blocks" => ...}` envelope),
    * linking only to URLs the renderer allows (`Render.Util.safe_url/1`),
    * for a `byline` or an `ingress`, holding only plain text: no `binding` or
      other live address, no child block and no key beyond its display keys
      (`plain_text_block?/1`), and
    * reusing no block id from an earlier fence in the same import.

  Anything else stays a plain code block. `@portable-doc/text` `fromMarkdown`
  follows the same rules; the shared cases live in the golden pack's
  `from-markdown/`.
  """

  alias Barkpark.PortableDoc.FromMarkdown.Url
  alias Barkpark.PortableDoc.Validate

  @max_blocks 50

  @allowed_types ~w(
    heading paragraph list code table callout divider diagram
    chart stat stats heatmap pullquote eyebrow byline ingress
  )

  # A byline or an ingress is masthead text and may hold nothing else: these
  # keys only, `id`, `text` and `role` strings, `bleed` and `locked` booleans,
  # a byline's `items` only strings, an ingress's `content` only text, code,
  # links and style marks. So no `binding`, no field-ref, valueref, blockref,
  # wikilink or tag, and no block or object where text goes.
  @plain_keys %{
    "byline" => ~w(type id text items role bleed locked),
    "ingress" => ~w(type id text content role bleed locked)
  }
  @string_keys ~w(id text role)
  @boolean_keys ~w(bleed locked)

  @style_marks for {name, %{"x-kind" => "style"}} <- Barkpark.PortableDoc.Spec.Marks.definitions(),
                   do: name

  # Fences may hold literal charts and stats, so an import validates under the
  # data-viz pack, never an app pack. A writer stores these packs beside the
  # blocks, or its own ratchet counts them as unknown block types.
  @packs ["data-viz"]

  @doc "The packs an import is validated under and declares when written."
  def packs, do: @packs

  def document(blocks), do: %{"blocks" => blocks, "packs" => @packs}

  @doc "The block types a fence may hold, at any depth."
  def allowed_types, do: @allowed_types

  @doc """
  The fence's blocks and the block ids seen so far with this fence's added, or
  `:error` when the fence must stay a code block.
  """
  @spec splice(String.t(), MapSet.t()) :: {:ok, [map()], MapSet.t()} | :error
  def splice(source, seen_ids) do
    with {:ok, blocks} when is_list(blocks) and blocks != [] <- Jason.decode(source),
         true <- length(blocks) <= @max_blocks,
         :ok <- Validate.validate(document(blocks)),
         {:ok, ids} <- scan([blocks], []),
         true <- Enum.all?(blocks, &allowed_block?/1),
         false <- Enum.any?(ids, &MapSet.member?(seen_ids, &1)) do
      {:ok, blocks, MapSet.union(seen_ids, MapSet.new(ids))}
    else
      _ -> :error
    end
  rescue
    _ -> :error
  end

  # A block of an allowed type whose nested blocks are all allowed too.
  defp allowed_block?(%{"type" => type} = block) when type in @allowed_types,
    do: Enum.all?(nested_blocks(block), &allowed_block?/1)

  defp allowed_block?(_), do: false

  # The blocks a block holds: a list item's `children` and every slot's blocks.
  defp nested_blocks(block) do
    item_children =
      for %{"children" => children} when is_list(children) <- list_of(block["items"]),
          child <- children,
          do: child

    slot_blocks =
      for {_name, slot} <- map_of(block["slots"]), is_list(slot), child <- slot, do: child

    item_children ++ slot_blocks
  end

  @doc """
  Whether a block passes the plain-text rule a fenced `byline` or `ingress`
  must meet: only its own display keys, `id`, `text` and `role` strings,
  `bleed` and `locked` booleans, a byline's `items` only strings, an
  ingress's `content` only `text` and `code` nodes, `link` nodes and style
  wrappers around such nodes, with style and `link` marks only. Every other
  type passes; the rest of `splice/2` checks it.
  """
  def plain_text_block?(%{"type" => type} = block) when is_map_key(@plain_keys, type) do
    Enum.all?(block, &plain_field?(&1, @plain_keys[type])) and plain_text_body?(block)
  end

  def plain_text_block?(_block), do: true

  defp plain_field?({key, value}, _keys) when key in @string_keys, do: is_binary(value)
  defp plain_field?({key, value}, _keys) when key in @boolean_keys, do: is_boolean(value)
  defp plain_field?({key, _value}, keys), do: key in keys

  defp plain_text_body?(%{"type" => "byline"} = block) do
    items = Map.get(block, "items", [])
    is_list(items) and Enum.all?(items, &is_binary/1)
  end

  defp plain_text_body?(%{"type" => "ingress"} = block),
    do: plain_inline?(Map.get(block, "content", []))

  defp plain_inline?(nodes) when is_list(nodes), do: Enum.all?(nodes, &plain_node?/1)
  defp plain_inline?(_nodes), do: false

  defp plain_node?(%{"type" => "text", "value" => value} = node) when is_binary(value),
    do: only_keys?(node, ~w(type value marks)) and plain_marks?(Map.get(node, "marks", []))

  defp plain_node?(%{"type" => "code", "value" => value} = node) when is_binary(value),
    do: only_keys?(node, ~w(type value))

  defp plain_node?(%{"type" => "link", "href" => href} = node) when is_binary(href),
    do: only_keys?(node, ~w(type href children)) and plain_inline?(Map.get(node, "children", []))

  defp plain_node?(%{"type" => type} = node) when type in @style_marks,
    do: only_keys?(node, ~w(type children)) and plain_inline?(Map.get(node, "children", []))

  defp plain_node?(_node), do: false

  defp plain_marks?(marks) when is_list(marks), do: Enum.all?(marks, &plain_mark?/1)
  defp plain_marks?(_marks), do: false

  defp plain_mark?(%{"type" => type} = mark) when type in @style_marks,
    do: only_keys?(mark, ~w(type))

  defp plain_mark?(%{"type" => "link", "href" => href} = mark) when is_binary(href),
    do: only_keys?(mark, ~w(type href))

  defp plain_mark?(_mark), do: false

  defp only_keys?(map, keys), do: Enum.all?(Map.keys(map), &(&1 in keys))

  defp list_of(value) when is_list(value), do: value
  defp list_of(_), do: []

  defp map_of(value) when is_map(value), do: value
  defp map_of(_), do: %{}

  # Every non-blank block id in the fence, or :error when an `href` in it is
  # unsafe or a byline or ingress in it fails the plain-text rule. It walks
  # every map value and list element, so a byline or ingress anywhere in the
  # payload is checked, not only where the schema puts blocks. Iterative;
  # Validate has already capped the depth.
  defp scan([], ids), do: {:ok, ids}

  defp scan([value | rest], ids) when is_map(value) or is_list(value) do
    if is_map(value) and
         ((Map.has_key?(value, "href") and Url.safe(value["href"]) != value["href"]) or
            not plain_text_block?(value)) do
      :error
    else
      children = if is_map(value), do: Map.values(value), else: value
      scan(Enum.reduce(children, rest, &[&1 | &2]), add_id(value, ids))
    end
  end

  defp scan([_leaf | rest], ids), do: scan(rest, ids)

  defp add_id(%{"id" => id, "type" => type}, ids) when is_binary(id) and is_binary(type) do
    if String.trim(id) == "", do: ids, else: [id | ids]
  end

  defp add_id(_value, ids), do: ids
end
