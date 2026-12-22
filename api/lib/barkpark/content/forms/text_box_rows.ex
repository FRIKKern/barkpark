defmodule Barkpark.Content.Forms.TextBoxRows do
  @moduledoc """
  List rows whose kind has no input of its own (a rich text, a slug, a file).
  `ArrayField` draws each in a one-line text box, a list or an object as its
  JSON.

  Posted as it was drawn, no one touched the row. Read as the row's words, a
  rich text became its own JSON, once more at every save of any field.
  `Barkpark.Content.Forms` asks here in the save, and the page's form holds what
  the save makes of such a list (`in?/1`).
  """

  @own_input ~w(string text number boolean url email date datetime image reference codelist) ++
               ~w(localizedText)

  @doc "Whether there is a list in `field` whose rows are drawn in text boxes."
  @spec in?(map()) :: boolean()
  def in?(%{"type" => "arrayOf", "of" => %{"type" => type} = of}),
    do: type not in ["composite", "arrayOf" | @own_input] or in?(of)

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
