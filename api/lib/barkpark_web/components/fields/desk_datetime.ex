defmodule BarkparkWeb.Components.Fields.DeskDatetime do
  @moduledoc """
  A `datetime` field in the desk, as the TanStack Studio draws it
  (barkpark-studio `DateTimeInput`, Sanity's date-time input, J31).

    * A text box in local time, `2026-09-06 11:00`. What is typed is
      committed when it reads as a date, on Enter or on leaving the box; an
      empty box clears the field; anything else is marked, and an alert under
      the box says the format. Half-typed dates never land.
    * The value is stored as an ISO instant in UTC, as TanStack stores it
      (`2026-09-07T09:00:00.000Z`).

  As in the old Studio (`FieldInputs`), the form posts only a hidden input;
  the box sits in a `phx-update="ignore"` part, and `BarkparkDatetimeField`
  (bp-datetime-field.js, its text mode) converts between them and keeps an
  unposted edit through a redraw. The old Studio keeps its datetime-local.
  """

  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  @doc "The field, from `FieldInputs.input/1`'s assigns."
  def datetime(%{field: %{"name" => name} = field} = assigns) do
    value = Map.get(assigns.editor_form || %{}, name, "")
    doc = Barkpark.Content.DraftId.published_id(to_string(assigns.doc_key))

    assigns =
      assign(assigns,
        n: name,
        v: value,
        doc: doc,
        label: field["title"] || name,
        required:
          Barkpark.Content.Validation.rules_at(field["validation"], :error)["required"] == true,
        locale: Gettext.get_locale(BarkparkWeb.Gettext),
        strings: Jason.encode!(strings())
      )

    ~H"""
    <div id={"bp-dt-wrap-#{@n}"} phx-hook="BarkparkDatetimeField" class="bp-datetime-field datetime" data-value={@v} data-doc={@doc} data-locale={@locale} data-strings={@strings}>
      <input type="hidden" name={"doc[#{@n}]"} value={@v} data-datetime-value phx-debounce="300" />
      <div id={"bp-dt-pick-#{@n}"} phx-update="ignore" class="bp-datetime-picker">
        <div class="datetime-box">
          <input type="text" id={@n} class="form-input input" autocomplete="off" data-datetime-text aria-label={@label} aria-required={@required && "true"} />
        </div>
        <p class="field-error" role="alert" hidden data-datetime-error></p>
      </div>
    </div>
    """
  end

  # The box's words, in the studio's language.
  defp strings do
    %{
      example: gettext("e.g. %{example}", example: "%{example}"),
      invalid: gettext("Not a valid date. Use the format %{format}.", format: "%{format}")
    }
  end
end
