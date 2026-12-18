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

  @type audience :: {non_neg_integer(), MapSet.t()}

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
