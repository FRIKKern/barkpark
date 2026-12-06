defmodule BarkparkWeb.Studio.Desk.PresenceField do
  @moduledoc """
  The field a person is in, as it may go into their presence meta
  (`LiveRefresh.put_field/3`), where every other person in the room reads it.

  The browser sends the TanStack Studio's path: field names joined by `.`,
  an array row named by its key (`meta.rows[_key=="r1"].rt`), a block of a
  rich text the same way (`body[_key=="b1"]`). `clean/2` reads it against the
  open document's schema and prints it again from what it read, so the meta
  never holds the browser's own text:

    * a name is one of the schema's field names at that place;
    * a key is letters, digits, `_` and `-`, at most 64 long, and only on
      an array or a rich text;
    * past the first place the schema does not know (a field of a named
      member type, a span inside a block), the path stops: the person is
      shown at the nearest place the schema names;
    * a path over 256 bytes, or whose first name is no field of the
      schema, is no path (nil).
  """

  @max_bytes 256
  @key ~r/\A[A-Za-z0-9_-]{1,64}\z/
  @step ~r/\A(?:\.([A-Za-z_][A-Za-z0-9_]*)|\[_key=="([^"]*)"\])/
  @head ~r/\A[A-Za-z_][A-Za-z0-9_]*/

  @doc "`path` as a schema path of `schema` (an editor schema, `%{fields: [...]}`), or nil."
  @spec clean(term(), map() | nil) :: String.t() | nil
  def clean(path, %{fields: fields}) when is_binary(path) and is_list(fields) do
    with true <- byte_size(path) <= @max_bytes,
         [name] <- Regex.run(@head, path),
         %{} = field <- named(fields, name) do
      walk(field, binary_part(path, byte_size(name), byte_size(path) - byte_size(name)), [name])
    else
      _ -> nil
    end
  end

  def clean(_path, _schema), do: nil

  defp walk(_field, "", out), do: print(out)

  defp walk(field, rest, out) do
    case Regex.run(@step, rest) do
      [step, name] ->
        case named(children(field), name) do
          nil -> print(out)
          next -> walk(next, cut(rest, step), [{:name, name} | out])
        end

      [step, "", key] ->
        if keyed?(field) and Regex.match?(@key, key),
          do: walk(rows(field), cut(rest, step), [{:key, key} | out]),
          else: print(out)

      _ ->
        print(out)
    end
  end

  defp cut(rest, step), do: binary_part(rest, byte_size(step), byte_size(rest) - byte_size(step))

  defp print(out) do
    out
    |> Enum.reverse()
    |> Enum.map_join(fn
      {:name, name} -> "." <> name
      {:key, key} -> ~s([_key=="#{key}"])
      name -> name
    end)
  end

  defp named(fields, name), do: Enum.find(fields, &match?(%{"name" => ^name}, &1))

  # The fields one step inside `field`: an object's own, an array row's.
  defp children(%{"fields" => fields}) when is_list(fields), do: fields
  defp children(%{"of" => _} = field), do: children(rows(field))
  defp children(%{fields: fields}) when is_list(fields), do: fields
  defp children(_field), do: []

  defp keyed?(%{"of" => _}), do: true
  defp keyed?(%{"type" => type}), do: type in ~w(richText array arrayOf)
  defp keyed?(_field), do: false

  # What a row of an array is: its one member, or every member's fields at
  # once (a row's own `_type` is not in the path).
  defp rows(%{"of" => %{} = member}), do: member

  defp rows(%{"of" => members}) when is_list(members),
    do: %{"fields" => Enum.flat_map(members, &children/1)}

  defp rows(_field), do: %{}
end
