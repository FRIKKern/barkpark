defmodule Barkpark.Content.Forms.StoredRows do
  @moduledoc """
  The stored row each row of a list is: `{:ok, row}`, or `:error` for none.

  The save and the page's form both ask here (`Barkpark.Content.Forms`). A row
  read against another row takes that row's custom blocks, objects and links by
  their keys, so in doubt it is none (#37435 review).

  By `_key` when every row on both sides has one of its own. Else by place, when
  both lists have the same keys in the same places (none counts as the same):
  nothing was moved, added or taken out that a key can show. And never a row of
  another `_type`.

  A row that is no object (a word, a reference, a picture, a language text) holds
  no blocks, and its input may post no `_key`: by place, as before.
  """

  @doc """
  The stored row of each of `rows`. `object?` says whether a row is an object.
  """
  @spec find(list(), list(), (term() -> boolean())) :: [{:ok, term()} | :error]
  def find(rows, stored, object?) do
    {keys, was} = {Enum.map(rows, &row_key/1), Enum.map(stored, &row_key/1)}
    keyed? = own_keys?(keys) and own_keys?(was)

    found =
      cond do
        keyed? ->
          by_key = Map.new(Enum.zip(was, stored))
          Enum.map(keys, &Map.fetch(by_key, &1))

        length(rows) == length(stored) ->
          Enum.map(stored, &{:ok, &1})

        true ->
          Enum.map(rows, fn _row -> :error end)
      end

    sure? = keyed? or keys == was

    Enum.zip_with(rows, found, fn row, one ->
      cond do
        not object?.(row) -> one
        sure? and same_type?(row, one) -> one
        true -> :error
      end
    end)
  end

  defp row_key(%{"_key" => key}) when is_binary(key) and key != "", do: key
  defp row_key(_row), do: nil

  defp own_keys?([]), do: false
  defp own_keys?(keys), do: nil not in keys and Enum.uniq(keys) == keys

  # A post may name no `_type` for a list of one member: that changes none.
  defp same_type?(%{"_type" => type}, {:ok, %{"_type" => was}})
       when is_binary(type) and is_binary(was),
       do: type == was

  defp same_type?(_row, _one), do: true
end
