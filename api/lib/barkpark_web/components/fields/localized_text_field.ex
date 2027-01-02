defmodule BarkparkWeb.Components.Fields.LocalizedTextField do
  @moduledoc """
  HEEx form component for v2 `localizedText` field type
  (masterplan-20260425-085425, Phase 0 lines 55+58, Decision 15).

  One input per language listed in `field.languages`. Plain format renders
  a `<textarea>`; rich format renders a `<bp-rich-text-editor>` Web
  Component (Task #11 WI4) bridged via a hidden input + `BarkparkFieldBridge`
  hook, mirroring the v1 `richText` clause in
  `BarkparkWeb.Components.FieldInputs.input/1`.

  ## Fallback chain wiring

  When the primary translation (first explicit language in
  `field.fallback_chain`) is missing but a fallback returns a value, an
  inline `<span class="warning">` is rendered indicating which fallback
  language is in use. This is the **missing-primary warning** required by
  Phase 0 line 58. Severity is encoded as `data-severity="warning"` for
  the Phase 3 severity DSL to consume later.

  Resolution itself is delegated to `Barkpark.Content.LocalizedText.resolve/2`.

  ## Assigns

    * `:field` (required) — `%Field{type: "localizedText", languages: [...], format: :plain | :rich, fallback_chain: [...]}`
    * `:value` — `%{language => text}` map (defaults to `%{}`)
    * `:errors` — `%{language => [error_message, ...]}` (defaults to `%{}`)
    * `:on_change` — `phx-change` event name
    * `:path` — input name path (optional)
    * `:readonly` — disable each language's `<textarea>` (defaults to `false`).
  """

  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  alias Barkpark.Content.LocalizedText
  alias BarkparkWeb.Studio.StudioLive.Handlers.LanguageRows

  # Mirrors the sentinel in `Barkpark.Content.LocalizedText` — used as the
  # DISPLAY fallback when a field has no configured `fallback_chain`.
  @first_non_empty "first-non-empty"

  attr :field, :map, required: true
  attr :value, :map, default: %{}
  attr :errors, :map, default: %{}
  attr :on_change, :string, default: nil
  attr :path, :string, default: ""
  attr :readonly, :boolean, default: false
  # Keys the rich-text `phx-update="ignore"` wrappers by document (and by the
  # Studio form generation), so switching documents remounts them instead of
  # posting the previous document's text (task-1a8a3e408d787608).
  attr :wrap_key, :string, default: ""
  # This field's bare path (`blurb`), in the desk only: a language's input
  # is then `id="blurb.nob"`, as Sanity's Studio names it. nil keeps `f-…`.
  attr :id_base, :string, default: nil
  # An array row's own id stem (`ArrayField`), so each row's language inputs
  # differ; nil keeps `f-<field name>`, which every row of an array shares.
  attr :row_id, :string, default: nil
  # Inside an object or a row: what the formatted text's editors are named by
  # (`LanguageRows.row/5`), so each stays with its row. nil at the top level.
  attr :row, :map, default: nil

  def localized_text_field(%{id_base: id_base} = assigns) when is_binary(id_base),
    do: BarkparkWeb.Components.Fields.LocalizedTabs.localized_tabs(defaults(assigns))

  def localized_text_field(assigns) do
    assigns = defaults(assigns)
    field = assigns.field
    value_map = assigns.value || %{}
    languages = field.languages || []
    chain = field.fallback_chain || []

    # With no configured fallback chain (the schema-parse default `[]`),
    # `LocalizedText.resolve/2` would always return `{:error, :no_value}` and the
    # display site below would flag valid content as untranslated. For DISPLAY
    # resolution only, treat an empty chain as "first non-empty language" so a
    # field WITH content resolves and only a genuinely empty map shows the banner.
    # The stored data contract / API (which returns the full map) is untouched.
    resolve_chain = if chain == [], do: [@first_non_empty], else: chain

    primary = LocalizedText.primary_language(chain)
    resolution = LocalizedText.resolve(value_map, resolve_chain)
    warning = build_warning(primary, resolution)

    assigns =
      assigns
      |> Map.put(:title, title_for(field))
      |> Map.put(:languages, languages)
      |> Map.put(:format, field.format || :plain)
      |> Map.put(:value_map, value_map)
      |> Map.put(:warning, warning)
      |> Map.put(:resolution, resolution)
      |> Map.put(:base_id, assigns.row_id || "f-#{field.name}")
      |> Map.put(:base_path, assigns.path)

    ~H"""
    <fieldset class="bp-field bp-field-localized" data-field-type="localizedText"
              data-field-name={@field.name} data-format={Atom.to_string(@format)}>
      <legend class="bp-field-title"><%= @title %></legend>

      <%= if @warning do %>
        <span class="warning bp-localized-warning"
              data-severity="warning"
              data-missing-primary={@warning.primary}
              data-using-fallback={@warning.using}>
          <%= gettext("primary translation `%{primary}` missing — using fallback `%{using}`", primary: @warning.primary, using: @warning.using) %>
        </span>
      <% end %>

      <%= if @resolution == {:error, :no_value} and @value_map != %{} do %>
        <span class="error bp-localized-empty" data-severity="error"><%= gettext("no translation available") %></span>
      <% end %>

      <%= for lang <- @languages do %>
        <div class="bp-localized-row" data-lang={lang}>
          <label class="bp-field-label" for={lang_id(@id_base, @base_id, lang)}>
            <%= lang %><%= if @warning && @warning.primary == lang,
              do: " " <> gettext("(primary, missing)") %>
          </label>
          <.lang_control
            field_name={@row_id || @field.name}
            lang={lang}
            format={@format}
            value={Map.get(@value_map, lang, "")}
            id={lang_id(@id_base, @base_id, lang)}
            name={input_name(@base_path, lang)}
            on_change={@on_change}
            readonly={@readonly}
            wrap_key={@wrap_key}
            row={@row}
            title={@title}
          />
          <%= for err <- lang_errors(@errors, lang) do %>
            <span class="error" data-error-for={lang}><%= err %></span>
          <% end %>
        </div>
      <% end %>
    </fieldset>
    """
  end

  @doc """
  One language's control: a `<textarea>` for plain text, or the rich-text
  editor bridged through a hidden input. The rows here and the desk's tabs
  (`LocalizedTabs`) draw the same one. `:aria_label` names a textarea that
  has no `<label>` of its own (the desk's tab panel).
  """
  attr :field_name, :string, required: true
  attr :lang, :string, required: true
  attr :format, :atom, default: :plain
  attr :value, :string, default: ""
  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :on_change, :string, default: nil
  attr :readonly, :boolean, default: false
  attr :wrap_key, :string, default: ""
  attr :row, :map, default: nil
  attr :title, :string, default: ""
  attr :aria_label, :string, default: nil
  attr :attrs, :list, default: [], doc: "more attributes for the textarea"

  # Inside an object or a row (`row`) the wrapper carries `data-pt-subfield`, the
  # place its row has now, and the hidden input the id bp-rt-rename.js and
  # bp-rt-leaving.js know, so the text follows its row on the page and words not
  # posted yet still go out when a patch takes the editor away.
  def lang_control(assigns) do
    {row, stem} = LanguageRows.wrapper(assigns.row, assigns.field_name)

    assigns =
      assign(assigns,
        row: row,
        wrap_id:
          if(row,
            do: "bp-rt-lang-#{row.id}-#{assigns.lang}#{LanguageRows.suffix(row, assigns.lang)}",
            else:
              "bp-rt-wrap-#{stem}-#{assigns.lang}" <>
                if(assigns.wrap_key == "", do: "", else: "-" <> assigns.wrap_key)
          ),
        hidden_id: if(row, do: "bp-rt-hidden-lang-#{row.id}-#{assigns.lang}", else: assigns.id)
      )

    ~H"""
    <%= if @format == :rich do %>
      <div id={@wrap_id} phx-update="ignore" phx-hook="BarkparkFieldBridge" data-pt-subfield={@row && @name}>
        <input
          type="hidden"
          id={@hidden_id}
          name={@name}
          value={@value}
          phx-debounce="500"
          data-lang={@lang}
        />
        <input :if={@row} type="hidden" name="_bp_rt_owner[]" value={LanguageRows.entry(@name, @row, @lang)} />
        <%!-- The row's label names the hidden input, so the editor body
              is named here: "<field> (<lang>)" (task-05710d91d03d7fc9). --%>
        <bp-rich-text-editor
          value={Barkpark.Content.LegacyRichHtml.for_editor(@value)}
          data-bridge-target={@hidden_id}
          data-lang={@lang}
          data-strings={BarkparkWeb.StudioLocale.component_strings(:rich_text)}
          data-label={"#{@title} (#{@lang})"}
          class="bp-localized-rich"
        ></bp-rich-text-editor>
      </div>
    <% else %>
      <textarea
        class={textarea_class(@format)}
        id={@id}
        name={@name}
        phx-change={@on_change}
        disabled={@readonly}
        data-lang={@lang}
        aria-label={@aria_label}
        {@attrs}
      ><%= BarkparkWeb.Components.FieldInputs.textarea_value(@value) %></textarea>
    <% end %>
    """
  end

  @doc false
  def defaults(assigns) do
    assigns
    |> Map.put_new(:value, %{})
    |> Map.put_new(:errors, %{})
    |> Map.put_new(:on_change, nil)
    |> Map.put_new(:path, "")
    |> Map.put_new(:readonly, false)
    |> Map.put_new(:wrap_key, "")
    |> Map.put_new(:id_base, nil)
    |> Map.put_new(:row_id, nil)
    |> Map.put_new(:row, nil)
    |> Map.put_new(:ranked, true)
    |> Map.put_new(:attrs, fn _lang -> [] end)
  end

  # ─── private ────────────────────────────────────────────────────────────────

  defp build_warning(nil, _), do: nil

  defp build_warning(primary, {:ok, lang, _text}) when lang != primary do
    %{primary: primary, using: lang}
  end

  defp build_warning(_, _), do: nil

  defp textarea_class(:rich), do: "bp-input bp-textarea bp-localized-rich"
  defp textarea_class(_), do: "bp-input bp-textarea"

  defp input_name("", lang), do: lang
  defp input_name(path, lang), do: "#{path}.#{lang}"

  defp lang_errors(errors, lang) when is_map(errors) do
    case Map.get(errors, lang) do
      list when is_list(list) -> list
      _ -> []
    end
  end

  defp lang_errors(_, _), do: []

  defp title_for(%{title: t}) when is_binary(t) and t != "", do: t
  defp title_for(%{name: n}) when is_binary(n), do: humanize(n)
  defp title_for(_), do: ""

  defp humanize(name) do
    name
    |> String.replace(~r/[_\-]+/, " ")
    |> String.split(" ", trim: true)
    |> Enum.map_join(" ", &String.capitalize/1)
  end

  defp lang_id(id_base, _base_id, lang) when is_binary(id_base), do: "#{id_base}.#{lang}"
  defp lang_id(_id_base, base_id, lang), do: "#{base_id}-#{lang}"
end
