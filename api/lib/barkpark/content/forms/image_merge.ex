defmodule Barkpark.Content.Forms.ImageMerge do
  @moduledoc """
  Two people who each change their own part of one image.

  An image is one value in the form: its picture, alt text, caption, crop. A
  post of one part carries the others as the page showed them, and wrote them
  back over another editor's save. Read here as an object is
  (`ObjectRebase`): only the parts the post changed are written, and a part
  held as a text per language is read language by language. A part both
  changed is the post's: the last save stands.

  Words belong to the picture they were written for. Where the store holds
  another picture than the post was made on, the store's image stands as it
  is; where the post chose another picture, the post's does.
  """

  # The focal point and the hotspot say one thing: taken together.
  @point ~w(focalX focalY hotspot)
  # Parts no person writes.
  @unseen ~w(_type _key asset url assetId width height lqip)

  @doc "`mine`, a post made on `base`, onto `theirs`, what the store holds."
  @spec merge(term(), term(), term()) :: term()
  def merge(mine, base, theirs) do
    with true <- is_map(mine),
         %{} = m <- object(mine),
         %{} = b <- object(base),
         %{} = t <- object(theirs),
         true <- t != b and picture(m) == picture(b) do
      if picture(t) == picture(b), do: parts(m, b, t), else: theirs
    else
      _ -> mine
    end
  end

  defp parts(mine, base, theirs) do
    point? = Map.take(mine, @point) != Map.take(base, @point)
    keys = Map.keys(mine) ++ Map.keys(base) ++ if(point?, do: @point, else: [])

    keys
    |> Enum.uniq()
    |> Enum.reduce(theirs, fn key, acc ->
      changed? =
        if key in @point, do: point?, else: Map.fetch(mine, key) != Map.fetch(base, key)

      case changed? && Map.fetch(mine, key) do
        false -> acc
        {:ok, value} -> Map.put(acc, key, part(value, base[key], theirs[key]))
        :error -> Map.delete(acc, key)
      end
    end)
  end

  # A text per language, where neither side holds anything else there.
  defp part(mine, base, theirs) do
    if languages?(mine) and languages?(none(base)) and languages?(none(theirs)),
      do: parts(mine, none(base), none(theirs)),
      else: mine
  end

  defp none(value) when value in [nil, ""], do: %{}
  defp none(value), do: value

  defp languages?(%{} = value) when not is_struct(value) and not is_map_key(value, "_ref"),
    do: Enum.all?(value, fn {_key, text} -> is_binary(text) end)

  defp languages?(_value), do: false

  # A bare address is an image with nothing but its picture.
  defp object(%{} = image) when not is_struct(image), do: image
  defp object(url) when is_binary(url) and url != "", do: %{"url" => url}
  defp object(_value), do: nil

  defp picture(%{"asset" => %{"_ref" => ref}}) when is_binary(ref) and ref != "", do: ref

  defp picture(image) do
    Enum.find_value(~w(url assetId), fn key ->
      value = Map.get(image, key)
      if is_binary(value) and value != "", do: value
    end)
  end

  @doc "Whether a person sees the same image in both: the picture and each part."
  @spec same?(term(), term()) :: boolean()
  def same?(a, b) do
    {a, b} = {object(a) || %{}, object(b) || %{}}
    picture(a) == picture(b) and Map.drop(a, @unseen) == Map.drop(b, @unseen)
  end

  @doc "The words `mine` changed from `base`: `{[part], text}` or `{[part, language], text}`."
  @spec changed(term(), term()) :: [{[String.t()], String.t()}]
  def changed(mine, base) do
    was = words(base)
    for {part, text} <- words(mine), Map.get(was, part) != text, do: {part, text}
  end

  @doc "`theirs`' new words that `merge/3` writes over: both changed that part."
  @spec lost(term(), term(), term()) :: [{[String.t()], String.t()}]
  def lost(mine, base, theirs) do
    with %{} = m <- object(mine),
         %{} = b <- object(base),
         %{} = t <- object(theirs),
         true <- picture(m) == picture(b) and picture(t) == picture(b) do
      {posted, was} = {words(m), words(b)}

      for {part, text} <- changed(t, b),
          Map.get(posted, part) not in [text, Map.get(was, part)],
          do: {part, text}
    else
      _ -> []
    end
  end

  @doc "`mine`'s new words that `merge/3` leaves out: theirs is another picture."
  @spec dropped(term(), term(), term()) :: [{[String.t()], String.t()}]
  def dropped(mine, base, theirs) do
    with %{} = m <- object(mine),
         %{} = b <- object(base),
         %{} = t <- object(theirs),
         true <- picture(m) == picture(b) and picture(t) != picture(b) do
      changed(m, b)
    else
      _ -> []
    end
  end

  defp words(image) do
    for {key, value} <- object(image) || %{},
        key not in @unseen,
        {part, text} <- texts(key, value),
        String.trim(text) != "",
        into: %{},
        do: {part, text}
  end

  defp texts(key, text) when is_binary(text), do: [{[key], text}]

  defp texts(key, value) do
    if languages?(value),
      do: for({"" <> _ = lang, text} <- value, lang != "_type", do: {[key, lang], text}),
      else: []
  end

  @doc "Whether `row` of a list of `of` is itself an image."
  @spec row?(term(), term()) :: boolean()
  def row?(of, %{} = row) when not is_struct(row) do
    members = List.wrap(of)
    type = Map.get(row, "_type")

    Enum.any?(members, fn member ->
      is_map(member) and member["type"] == "image" and
        if(type, do: type in ["image", member["name"]], else: length(members) == 1)
    end)
  end

  def row?(_of, _row), do: false

  @doc """
  Each image of a post, `{path, mine, base, theirs}`, through objects and
  rows with a `_key`, which the path names a row by.
  """
  def each(fields, mine, base, theirs, at \\ [])

  def each(fields, %{} = mine, base, theirs, at) when is_list(fields) do
    {base, theirs} = {map(base), map(theirs)}

    Enum.flat_map(fields, fn
      %{"name" => name} = field when is_binary(name) and is_map_key(mine, name) ->
        one(field, mine[name], base[name], theirs[name], at ++ [name])

      _field ->
        []
    end)
  end

  def each(_fields, _mine, _base, _theirs, _at), do: []

  defp one(%{"type" => "image"}, mine, base, theirs, at), do: [{at, mine, base, theirs}]

  defp one(%{"type" => "composite"} = field, mine, base, theirs, at),
    do: each(field["fields"], mine, base, theirs, at)

  defp one(%{"type" => "arrayOf", "of" => of}, rows, base, theirs, at) when is_list(rows) do
    {base, theirs} = {by_key(base), by_key(theirs)}

    Enum.flat_map(rows, fn
      %{"_key" => key} = row when is_binary(key) and key != "" ->
        {b, t} = {base[key], theirs[key]}

        if row?(of, row),
          do: [{at ++ [key], row, b, t}],
          else: each(member_fields(of, row), row, b, t, at ++ [key])

      _row ->
        []
    end)
  end

  defp one(_field, _mine, _base, _theirs, _at), do: []

  defp member_fields(of, row) do
    members = List.wrap(of)
    type = Map.get(row, "_type")

    Enum.find_value(members, fn member ->
      if is_map(member) and (member["name"] == type or (is_nil(type) and length(members) == 1)),
        do: member["fields"]
    end)
  end

  defp by_key(rows) when is_list(rows),
    do: for(%{"_key" => key} = row <- rows, into: %{}, do: {key, row})

  defp by_key(_rows), do: %{}

  defp map(%{} = value) when not is_struct(value), do: value
  defp map(_value), do: %{}
end
