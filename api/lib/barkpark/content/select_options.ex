defmodule Barkpark.Content.SelectOptions do
  @moduledoc """
  ONE normaliser for a `select` field's `options` list, shared by the top-level
  field renderer (`BarkparkWeb.Components.FieldInputs`) and the composite
  sub-field renderer (`BarkparkWeb.Components.Fields.CompositeField`) so the
  two can never disagree on what an option looks like.

  Gyldendal parity E1.5 — Sanity declares `options.list` as either bare values
  or `{title, value}` pairs and renders the TITLE ("Lik bredde"), storing the
  VALUE ("equal"). Barkpark schemas may now do the same:

      "options": ["equal", "left-larger"]
      "options": [{"value": "equal", "title": "Lik bredde"}, …]
      "options": [{"value": "equal", "label": "Lik bredde"}, …]   # legacy key

  Every shape normalises to `[%{value: String.t(), label: String.t()}]`.
  Sanity's own shape, `"options": {"list": […], "layout": "radio"}`, carries
  the same list; `list/1` reads it from either shape, and `normalize/1` and
  `values/1` read it through `list/1`, so either shape gives the same options. A `"layout": "radio"`
  on the field, or Sanity's `options.layout: "radio"`, asks for a radio group
  instead of a `<select>`; `radio?/1` reads both from a raw field map or a
  `%Field{}` struct.
  """

  @type option :: %{value: String.t(), label: String.t()}

  @spec normalize(term()) :: [option()]
  def normalize(opts) when is_list(opts) do
    opts
    |> Enum.map(fn
      %{"value" => v} = o ->
        %{value: to_string(v), label: to_string(label_of(o, v))}

      %{value: v} = o ->
        %{value: to_string(v), label: to_string(label_of(o, v))}

      v when is_binary(v) or is_atom(v) or is_number(v) ->
        %{value: to_string(v), label: to_string(v)}

      _ ->
        nil
    end)
    |> Enum.reject(&is_nil/1)
  end

  def normalize(%{} = opts), do: opts |> list() |> normalize()
  def normalize(_), do: []

  @doc "The stored values, in declaration order — what `val in values(opts)` tests."
  @spec values(term()) :: [String.t()]
  def values(opts), do: opts |> normalize() |> Enum.map(& &1.value)

  @doc """
  The declared value whose text is `text`: with the options `[1, 2]`, `"2"`
  gives `2`. An option that is that text itself comes first, and a text no
  option has is given back as it is.
  """
  @spec declared(term(), String.t()) :: term()
  def declared(opts, text) when is_binary(text) do
    values =
      opts
      |> list()
      |> Enum.map(fn
        %{"value" => v} -> v
        %{value: v} -> v
        v -> v
      end)

    if text in values,
      do: text,
      else:
        Enum.find(values, text, &((is_number(&1) or is_boolean(&1)) and to_string(&1) == text))
  end

  @doc "The declared option list: a bare list, or the `list` inside Sanity's options map."
  @spec list(term()) :: list()
  def list(opts) when is_list(opts), do: opts
  def list(%{"list" => l}) when is_list(l), do: l
  def list(%{list: l}) when is_list(l), do: l
  def list(_), do: []

  @doc "True when the field asks for a radio group: `layout` on the field or in its options."
  @spec radio?(map()) :: boolean()
  def radio?(%{"layout" => "radio"}), do: true
  def radio?(%{layout: "radio"}), do: true
  def radio?(%{"options" => %{"layout" => "radio"}}), do: true
  def radio?(%{"options" => %{layout: "radio"}}), do: true
  def radio?(%{options: %{"layout" => "radio"}}), do: true
  def radio?(%{options: %{layout: "radio"}}), do: true
  def radio?(%{raw: %{} = raw}), do: radio?(raw)
  def radio?(_), do: false

  defp label_of(o, v) do
    Map.get(o, "title") || Map.get(o, :title) || Map.get(o, "label") || Map.get(o, :label) || v
  end
end
