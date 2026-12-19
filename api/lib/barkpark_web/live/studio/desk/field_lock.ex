defmodule BarkparkWeb.Studio.Desk.FieldLock do
  @moduledoc """
  A field made read-only by a condition (`"readOnly" => %{"field" => "stage",
  "operator" => "eq", "value" => "done"}`), as the desk draws it.

  While the condition holds the field is locked for every viewer, admin or
  not, as in the TanStack Studio and Sanity: it is editor behaviour, and the
  way to unlock it is to change the field the condition reads.

  HOW A LOCKED FIELD POSTS. On purpose, two ways:

    * A text field (#{inspect(~w(string text url email slug number))}) keeps its
      input and gets the `readonly` attribute. A `readonly` input still posts
      the value the form drew. The save drops a posted value that equals what
      the form drew for the row this tab last saved or loaded, and keeps what
      the store holds; a posted value that differs from it is written
      (`Barkpark.Content.Forms.edited_keys/4`). The text stays focusable and
      selectable.
    * Any other type is drawn display-only with no input at all
      (`FieldInputs`' read-only clause). Nothing is posted and the save keeps
      the stored value. A checkbox or a select ignores `readonly`, and
      `disabled` on a switch would drop its hidden `false`.

  A field that declares `"readOnly" => true` is not touched here: an admin
  keeps its input and a non-admin sees it display-only, as the server's write
  rule (`Barkpark.Content.ReadOnlyFields`) has it.

  The marker is the render-time key `"lockedByRule"`. It is never stored.
  """

  alias Barkpark.Content.Envelope
  alias Barkpark.Content.ReadOnlyFields

  @text_types ~w(string text url email slug number)

  @doc """
  `field` with a conditional `readOnly` resolved against `form`, a map or a
  list of maps from `values/2` (locked when the condition holds on any).

  Outside the desk this is `ReadOnlyFields.resolve_for/2`. In the desk a held
  condition also sets `"lockedByRule" => true`; a text field then keeps its
  input (`"readOnly" => false`), any other type is display-only
  (`"readOnly" => true`).
  """
  @spec resolve(map(), map() | [map() | nil] | nil, boolean()) :: map()
  def resolve(%{"readOnly" => %{} = rule} = field, form, true) when map_size(rule) > 0 do
    case resolve_any(field, form) do
      %{"readOnly" => true} = locked ->
        locked
        |> Map.put("lockedByRule", true)
        |> Map.put("readOnly", not text?(field))

      open ->
        open
    end
  end

  def resolve(field, form, _desk?), do: resolve_any(field, form)

  # Locked when the condition holds on any of the value maps.
  defp resolve_any(field, forms) when is_list(forms) do
    resolved = Enum.map(forms, &ReadOnlyFields.resolve_for(field, &1))
    Enum.find(resolved, &match?(%{"readOnly" => true}, &1)) || List.first(resolved, field)
  end

  defp resolve_any(field, form), do: ReadOnlyFields.resolve_for(field, form)

  @doc """
  What a condition reads, for `resolve/3`: the raw `form`, and for a saved
  document also `form` with the row's envelope keys over it (`_id`, `_type`,
  `_createdAt`, `_updatedAt`, …, `Envelope.system_keys/1`). The field locks when
  the condition holds on either, as the server's write check reads the content
  and the row (`ReadOnlyFields.check/5`). So `{"field": "_createdAt",
  "operator": "non_empty"}` holds once a document is saved and not before, and
  `"empty"` holds on the raw content, saved or not.
  """
  @spec values(map() | nil, map() | nil) :: [map()]
  def values(form, %{inserted_at: at} = doc) when not is_nil(at),
    do: [form || %{}, Map.merge(form || %{}, Envelope.system_keys(doc))]

  def values(form, _doc), do: [form || %{}]

  @doc "Whether `field` is locked by its condition (set by `resolve/3`)."
  @spec locked?(map()) :: boolean()
  def locked?(%{"lockedByRule" => true}), do: true
  def locked?(_field), do: false

  defp text?(%{"type" => type}), do: type in @text_types
  defp text?(_field), do: false
end
