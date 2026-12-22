defmodule Barkpark.Content.Forms.TextBoxRows do
  @moduledoc """
  List rows whose kind has no input of its own (a rich text, a slug, a file).
  `ArrayField` draws each in a one-line text box, a list or an object as its
  JSON.

  Posted as it was drawn, no one touched the row. Read as the row's words, a
  rich text became its own JSON, once more at every save of any field.
  `Barkpark.Content.Forms` asks here in the save, and the page's form holds what
  the save made of such a list (`in?/1`, `as_stored/3`). After a refused save it
  holds what was typed (`as_typed/4`).
  """

  alias Barkpark.Content.Forms.StoredRows

  @own_input ~w(string text number boolean url email date datetime image reference codelist) ++
               ~w(localizedText select composite arrayOf)

  @doc "Whether a row of the kind `of` is drawn in a text box."
  @spec box?(map()) :: boolean()
  def box?(%{"type" => type}) when is_binary(type), do: type not in @own_input
  def box?(_of), do: false

  @doc "Whether there is a list in `field` whose rows are drawn in text boxes."
  @spec in?(map()) :: boolean()
  def in?(%{"type" => "arrayOf", "of" => %{} = of}), do: box?(of) or in?(of)

  def in?(%{"type" => "arrayOf", "of" => members}) when is_list(members),
    do: Enum.any?(members, &(&1["type"] == "composite" and in?(&1)))

  def in?(%{"type" => "composite", "fields" => subs}) when is_list(subs),
    do: Enum.any?(subs, &in?/1)

  def in?(_field), do: false

  @doc """
  Whether `posted` is what the text box of the stored `row` was drawn with.

  A rich text's HTML counts too. A slug or a reference stored as a text does not:
  it is rewritten when the list is saved (owner rulings #42, #43).
  """
  @spec untouched?(map(), term(), term()) :: boolean()
  def untouched?(_of, posted, row) when is_binary(posted) and (is_list(row) or is_map(row)),
    do: posted == Jason.encode!(row)

  def untouched?(%{"type" => "richText"}, posted, row),
    do: is_binary(posted) and posted == row

  def untouched?(_of, _posted, _row), do: false

  @doc """
  `form`, the fields of a post that was stored, as the page's form holds them,
  with each list drawn in text boxes as `stored` holds it. Else the next post is
  an edit no one made: with another editor's save in between, the save and the
  form read a row against two versions, and a text was wrapped once more.

  Nothing else is taken from `stored`. Which stored row an object in a list is,
  `StoredRows` says; one that is none of them stays as it is.
  """
  @spec as_stored(map(), map(), map() | nil) :: map()
  def as_stored(form, stored, %{fields: fields}) when is_list(fields),
    do: subfields(fields, form, stored)

  def as_stored(form, _stored, _schema), do: form

  defp subfields(fields, form, stored) do
    Enum.reduce(fields, form, fn
      %{"name" => name} = field, acc when is_map_key(acc, name) and is_map_key(stored, name) ->
        if in?(field), do: Map.put(acc, name, lists(field, acc[name], stored[name])), else: acc

      _field, acc ->
        acc
    end)
  end

  defp lists(%{"type" => "composite", "fields" => subs}, %{} = value, %{} = stored)
       when is_list(subs),
       do: subfields(subs, value, stored)

  defp lists(%{"type" => "arrayOf", "of" => of}, rows, stored)
       when is_list(rows) and is_list(stored) do
    if boxes_only?(of) do
      stored
    else
      Enum.zip_with(rows, StoredRows.find(rows, stored, &is_map/1), fn
        %{} = row, {:ok, %{} = one} -> lists(member(of, row), row, one)
        row, _found -> row
      end)
    end
  end

  defp lists(_field, value, _stored), do: value

  # A list of such rows, or of such lists: nothing else is in it.
  defp boxes_only?(%{"type" => "arrayOf", "of" => of}), do: boxes_only?(of)
  defp boxes_only?(of), do: box?(of)

  defp member([one], _row), do: one
  defp member(of, row) when is_list(of), do: Enum.find(of, %{}, &(&1["name"] == row["_type"]))
  defp member(of, _row), do: of

  @doc """
  The row the form holds after a refused save: the stored row if no one touched
  it, else the text of its box. `row` is the posted row in storage shape, and
  `found` the stored one.
  """
  @spec as_typed(map(), term(), term(), {:ok, term()} | :error) :: term()
  def as_typed(of, _row, posted, found) when is_binary(posted) do
    case found do
      {:ok, was} -> if untouched?(of, posted, was), do: was, else: posted
      :error -> posted
    end
  end

  def as_typed(_of, row, _posted, _found), do: row

  @doc """
  The posted `rows` of `field`, each rich text stored as HTML with the line
  breaks that a one-line box took out. `found` is the stored row of each
  (`{:ok, row}` or `:error`).

  A list with a line break in a row was not posted by a page: it is a move of
  the server's own, and each row is as it is.
  """
  @spec with_line_breaks(map(), list(), list()) :: list()
  def with_line_breaks(%{"of" => %{"type" => "richText"}}, rows, found) do
    if Enum.any?(rows, &(is_binary(&1) and one_line(&1) != &1)) do
      rows
    else
      Enum.zip_with(rows, found, fn
        row, {:ok, html} when is_binary(row) and row != "" and is_binary(html) ->
          if row == one_line(html), do: html, else: row

        row, _found ->
          row
      end)
    end
  end

  def with_line_breaks(_field, rows, _found), do: rows

  defp one_line(text), do: String.replace(text, ["\r", "\n"], "")
end
