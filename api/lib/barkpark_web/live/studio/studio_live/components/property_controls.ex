defmodule BarkparkWeb.Studio.StudioLive.Components.PropertyControls do
  @moduledoc """
  What the control on a Beta property row takes from its schema field: a
  select's choices, and an image picker's alt text and focal point
  (task-6f2b84a0e32688ad), so Beta offers what Classic does.

  `describe/2` puts them on the field's descriptor. `apply_to/2` puts them on
  the RENDER copy of the bound block, never the stored one. A free block has no
  descriptor and keeps its own options.
  """
  use Gettext, backend: BarkparkWeb.Gettext

  alias Barkpark.Content.SelectOptions
  alias BarkparkWeb.Components.FieldInputs

  @doc "The descriptor with the controls its schema `field` declares."
  @spec describe(map(), map() | nil) :: map()
  def describe(%{type: "field-select"} = descriptor, field) do
    field = field || %{}
    declared = SelectOptions.list(field["options"] || field[:options])
    options = declared |> Enum.filter(&usable?/1) |> SelectOptions.normalize()
    Map.put(descriptor, :select_options, options)
  end

  def describe(%{type: "field-image"} = descriptor, field),
    do: Map.put(descriptor, :picker, FieldInputs.image_picker_flags(field))

  def describe(descriptor, _field), do: descriptor

  @doc "The block to draw, with the controls from its descriptor (nil when it has none)."
  @spec apply_to(map(), map() | nil) :: map()
  def apply_to(%{"type" => "field-select"} = block, %{select_options: options}) do
    value = text(block["value"])
    choices = for o <- options, do: %{"value" => o.value, "label" => o.label}

    # Without a matching option the browser silently displays the first choice.
    choices =
      if Enum.any?(options, &(&1.value == value)) do
        choices
      else
        label = if value == "", do: gettext("Select…"), else: value
        [%{"value" => value, "label" => label} | choices]
      end

    Map.merge(block, %{"value" => value, "options" => choices})
  end

  def apply_to(block, %{picker: %{} = flags}) when is_map(block),
    do: Map.put(block, :__picker, flags)

  def apply_to(block, _descriptor), do: block

  # A choice whose value or shown title is an object or a list is left out, in
  # Beta only: `SelectOptions` crashes on an object, and Classic, which shares it,
  # still draws a list of text.
  defp usable?(%{} = option) do
    value = Map.get(option, "value", option[:value])
    title = option["title"] || option[:title] || option["label"] || option[:label]
    not Enum.any?([value, title], &(is_map(&1) or is_list(&1)))
  end

  defp usable?(_option), do: true

  defp text(value) when is_binary(value) or is_atom(value) or is_number(value),
    do: to_string(value)

  defp text(_value), do: ""
end
