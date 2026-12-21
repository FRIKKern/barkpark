defmodule Barkpark.Content.Derived.Disclosure do
  @moduledoc """
  Who may read a field, so a derived rule never copies a value to readers
  who could not read its source (gh-23013).

  A field's audience mirrors `Barkpark.Content.Envelope`'s read rules:

    * `private: true`, `visibility: "private"` or `encrypted: true`: admins
      only;
    * `visibility: "owner_only"`: the row's owner;
    * a non-empty `readable_by`: the users and tokens it names (it also
      widens the rules above, as on a read);
    * anything else: every reader of the row.

  The schema narrows it: a `visibility: "private"` schema is read with a
  token only, and an `owner_scoped` schema by each row's owner only.

  `allowed?/3` holds when every reader of the target can already read the
  source. An owner on one row is not the owner on another, so an owner-only
  source on a referenced document passes only into an admin-only target.
  """

  alias Barkpark.Content.Forms
  alias Barkpark.Crypto.FieldCipher

  @type audience :: {non_neg_integer(), MapSet.t()}

  # Declared depth walked by `scrub/5`, as `Barkpark.Content.Envelope` does.
  @max_depth 32

  # Ranks: who reads the field, widest last.
  @nobody 0
  @owner 1
  @authenticated 2
  @everyone 3

  @doc "The audience of `field` (a raw schema field map) on a row of `schema`."
  @spec audience(map() | nil, map() | nil) :: audience()
  def audience(field, schema) do
    field = if is_map(field), do: field, else: %{}
    grants = field |> attr("readable_by") |> list() |> MapSet.new()

    base =
      cond do
        truthy?(attr(field, "private")) or truthy?(attr(field, "encrypted")) -> @nobody
        attr(field, "visibility") == "private" -> @nobody
        attr(field, "visibility") == "owner_only" -> @owner
        MapSet.size(grants) > 0 -> @nobody
        true -> @everyone
      end

    clamp({base, grants}, schema)
  end

  @doc """
  Whether a value read from `source` may be written to `target`. `same_row?`
  is true when both fields sit on the same document.
  """
  @spec allowed?(audience(), audience(), boolean()) :: boolean()
  def allowed?({@everyone, _}, _target, _same_row?), do: true

  def allowed?({source, source_grants}, {target, target_grants}, same_row?) do
    base_ok =
      target == @nobody or (target == @owner and source == @owner and same_row?) or
        (target in [@owner, @authenticated] and source == @authenticated)

    grants_ok = source >= @authenticated or MapSet.subset?(target_grants, source_grants)

    base_ok and grants_ok
  end

  @doc """
  `value`, read from `field` on a row of `schema`, with every nested child
  that fewer readers may read than `target` removed. The walk follows the
  declared shape (`fields` of an object, `of` of an array), as
  `Barkpark.Content.Envelope` does on a read: the source field passing as a
  whole says nothing about a `private` child inside it. Ciphertext is never
  copied, at any depth: a subtree no declaration describes (an undeclared
  key, an untyped array, unrestricted rich text) still loses every
  ciphertext envelope inside it. A rich-text value with any narrower
  declared object is not copied at all (nil), and nothing below
  #{@max_depth} levels is.
  """
  @spec scrub(term(), map() | nil, map() | nil, audience(), boolean()) :: term()
  def scrub(value, field, schema, target, same_row?),
    do: scrub(value, field, {schema, target, same_row?}, 1)

  defp scrub(_value, _field, _ctx, depth) when depth > @max_depth, do: nil

  defp scrub(value, field, ctx, depth) do
    cond do
      FieldCipher.encrypted?(value) -> nil
      not is_map(field) -> strip_cipher(value, depth)
      attr(field, "type") == "richText" -> rich_text(value, field, ctx, depth)
      is_map(value) -> scrub_children(value, list(attr(field, "fields")), ctx, depth)
      is_list(value) -> scrub_items(value, members(field), ctx, depth)
      true -> value
    end
  end

  defp rich_text(value, field, ctx, depth),
    do: if(narrower_inside?(field, ctx), do: nil, else: strip_cipher(value, depth))

  # Every ciphertext envelope anywhere below, whatever the schema declares.
  # A map key or list item holding one is dropped; past @max_depth, nothing
  # is copied.
  defp strip_cipher(_value, depth) when depth > @max_depth, do: nil

  defp strip_cipher(value, depth) when is_map(value) do
    for {key, child} <- value, not FieldCipher.encrypted?(child), into: %{} do
      {key, strip_cipher(child, depth + 1)}
    end
  end

  defp strip_cipher(value, depth) when is_list(value) do
    for item <- value, not FieldCipher.encrypted?(item), do: strip_cipher(item, depth + 1)
  end

  defp strip_cipher(value, _depth), do: value

  defp scrub_children(value, kids, ctx, depth) do
    Enum.reduce(value, %{}, fn {key, child}, acc ->
      kid = Enum.find(kids, &(is_map(&1) and attr(&1, "name") == key))

      cond do
        FieldCipher.encrypted?(child) -> acc
        kid && not readable?(kid, ctx) -> acc
        true -> Map.put(acc, key, scrub(child, kid, ctx, depth + 1))
      end
    end)
  end

  defp scrub_items(value, [], _ctx, depth), do: strip_cipher(value, depth)

  defp scrub_items(value, members, ctx, depth) do
    value
    |> Enum.reject(&FieldCipher.encrypted?/1)
    |> Enum.map(fn item ->
      type = if is_map(item), do: item["_type"]

      # An item of no known member gets every member's restrictions.

      case members do
        [member] ->
          scrub_item(item, member, ctx, depth)

        _ ->
          case Forms.member_for(members, type) do
            %{} = member -> scrub_item(item, member, ctx, depth)
            nil -> Enum.reduce(members, item, &scrub_item(&2, &1, ctx, depth))
          end
      end
    end)
    |> Enum.reject(&(&1 == :dropped))
  end

  defp scrub_item(:dropped, _member, _ctx, _depth), do: :dropped

  defp scrub_item(item, member, ctx, depth) do
    if readable?(member, ctx), do: scrub(item, member, ctx, depth + 1), else: :dropped
  end

  defp members(field) do
    case attr(field, "of") do
      %{} = of -> [of]
      of when is_list(of) -> Enum.filter(of, &is_map/1)
      _ -> []
    end
  end

  defp readable?(field, {schema, target, same_row?}),
    do: allowed?(audience(field, schema), target, same_row?)

  # Any declared field anywhere below `field` that `target` may not read.
  defp narrower_inside?(field, ctx) when is_map(field) do
    Enum.any?(field, fn {_key, inner} -> narrower?(inner, ctx) end)
  end

  defp narrower?(inner, ctx) when is_list(inner), do: Enum.any?(inner, &narrower?(&1, ctx))

  defp narrower?(inner, ctx) when is_map(inner) do
    (Map.has_key?(inner, "name") and not readable?(inner, ctx)) or narrower_inside?(inner, ctx)
  end

  defp narrower?(_inner, _ctx), do: false

  # The schema caps who reads any of its fields. Grants never reach past the
  # row: an owner-scoped row hides its fields from a granted non-owner.
  defp clamp({base, grants}, schema) do
    cond do
      truthy?(attr(schema, "owner_scoped")) -> {min(base, @owner), MapSet.new()}
      attr(schema, "visibility") == "private" -> {min(base, @authenticated), grants}
      true -> {base, grants}
    end
  end

  @atoms %{
    "private" => :private,
    "encrypted" => :encrypted,
    "visibility" => :visibility,
    "readable_by" => :readable_by,
    "owner_scoped" => :owner_scoped
  }

  defp attr(map, key) when is_map(map), do: Map.get(map, key, Map.get(map, @atoms[key]))

  defp attr(_map, _key), do: nil

  defp truthy?(value), do: value in [true, "true"]

  defp list(value) when is_list(value), do: value
  defp list(_), do: []
end
