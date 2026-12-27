defmodule BarkparkWeb.Studio.Desk.ImageParts do
  @moduledoc """
  The desk's image field around its picker, as the TanStack Studio's
  (`ImageInput.tsx`, J12): what an EMPTY field writes, the image's own
  fields under the image, and the look of its "Edit hotspot and crop"
  dialog.

  THE SHAPE. A new image in an empty field takes Sanity's canonical value,
  `{_type: "image", asset: {_type: "reference", _ref}}` (TanStack's
  `pickedImage`), only where `Barkpark.Content.CanonicalShapes` writes the
  canonical shapes for the document's type: the box's
  `:canonical_shape_writes` flag is on and the type is not plugin-owned.
  Off (the default), a new image is written as `{url, assetId, …}`, as
  before, until the box's readers take both shapes. A schema's own
  `valueShape: "assetRef"` asks for the reference shape either way
  (`FieldInputs.image_value_shape/1`). A field already holding the legacy
  shape keeps it: the picker would otherwise write a reference it has no ref
  for. A field already holding the reference shape keeps that.
  The hotspot `{x, y, width, height}`, the crop `{top, bottom, left,
  right}` and the declared fields (`alt`) sit on the image object in either
  shape, as Sanity stores them (docs/contracts/schema-v2.md "Stored value
  shapes"). The save path is the picker's hidden input, as before: nothing
  here writes.

  THE IMAGE'S FIELDS. Each declared string or text subfield is a field of
  its own under the image (TanStack's `FieldView` per `field.fields`): its
  title as the label, its "Field actions" place, an input named by its path
  (`mainImage.alt`). The input belongs to no form (`form`, an id no form
  has): what is typed goes to the picker (`bp-desk-image.js`), which puts
  it on the image object and saves the field as a whole.

  LANGUAGES. An alt text can be stored one per language, `{nob: "…", eng:
  "…"}`. It has the desk's language tabs (`LocalizedTabs`), a box for each
  language it holds: what is typed in one (`alt.nob`) is written in that
  language, and an emptied one keeps its tab. It was one empty box, whose first
  letter took the place of every language. A stored value no box can hold is
  shown read-only, for the same reason.

  THE DIALOG is drawn by `bp-desk-image.js` into the page's body, over the
  form; its look is here (`sheet/1`), in the desk's tokens.
  """
  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext

  alias Barkpark.Content.CanonicalShapes
  alias BarkparkWeb.Components.Fields.DomId
  alias BarkparkWeb.Components.Fields.LocalizedTextField
  alias BarkparkWeb.Studio.Desk.FieldActions

  @part_types ~w(string text)
  # An id no element of the page has: the input is in no form.
  @no_form "dk-image-part-no-form"

  @doc """
  The value shape an image field of a `type` document asks its picker for in
  the desk: `"asset-ref"` when `CanonicalShapes` writes canonical shapes for
  `type` and the stored value is not the legacy shape (a URL string, or a map
  naming `url` or `assetId` without an `asset`); else nil, the picker's
  `{url, assetId}`.
  """
  @spec value_shape(term(), String.t() | nil) :: String.t() | nil
  def value_shape(stored, type) do
    if CanonicalShapes.canonical_write?(type) and not legacy?(stored), do: "asset-ref"
  end

  defp legacy?(%{"asset" => %{}}), do: false
  defp legacy?(%{} = map), do: Map.has_key?(map, "url") or Map.has_key?(map, "assetId")

  defp legacy?(text) when is_binary(text) do
    case String.trim(text) do
      "" ->
        false

      "{" <> _ = json ->
        case Jason.decode(json) do
          {:ok, %{} = map} -> legacy?(map)
          _ -> true
        end

      _url ->
        true
    end
  end

  defp legacy?(_), do: false

  @doc "The subfields drawn under the image: its declared string and text fields."
  @spec parts(map()) :: [map()]
  def parts(%{"fields" => fields}) when is_list(fields),
    do: Enum.filter(fields, &(is_map(&1) and is_binary(&1["name"]) and &1["type"] in @part_types))

  def parts(_field), do: []

  @doc "Whether the image declares `name` as one of the subfields drawn under it."
  @spec part?(map(), String.t()) :: boolean()
  def part?(field, name), do: Enum.any?(parts(field), &(&1["name"] == name))

  attr :field, :map, required: true, doc: "the image field's schema"
  attr :value, :any, required: true, doc: "the stored image value (a map or its JSON)"
  attr :locked, :boolean, default: false, doc: "the image field is read-only here"

  @doc "The image's own fields, each a `.field` of its own under the image."
  def fields(assigns) do
    assigns =
      assign(assigns,
        image: assigns.field["name"],
        image_id: DomId.desk_segment(assigns.field["name"]),
        parts: parts(assigns.field),
        stored: decoded(assigns.value)
      )

    ~H"""
    <.part
      :for={part <- @parts}
      part={part}
      name={part["name"]}
      path={"#{@image}.#{part["name"]}"}
      id={@image_id <> "." <> DomId.desk_segment(part["name"])}
      image_id={@image_id}
      kind={kind(part["name"], @stored[part["name"]])}
      locked={@locked}
    />
    """
  end

  attr :part, :map, required: true
  attr :name, :string, required: true
  attr :path, :string, required: true
  attr :id, :string, required: true
  attr :image_id, :string, required: true
  attr :kind, :any, required: true, doc: "what `kind/2` makes of the stored value"
  attr :locked, :boolean, required: true

  defp part(%{kind: {:text, text}} = assigns) do
    assigns = assign(assigns, text: text, no_form: @no_form)

    ~H"""
    <div class="editor-field field dk-image-part">
      <label class="editor-field-label" for={@id}>{@part["title"] || @name}</label>
      <FieldActions.menu name={@path} paste={not @locked} />
      <input
        :if={@part["type"] == "string"}
        id={@id}
        type="text"
        class="form-input"
        form={@no_form}
        value={@text}
        readonly={@locked}
        data-desk-image-part={@name}
        data-desk-image-for={@image_id}
      />
      <textarea
        :if={@part["type"] == "text"}
        id={@id}
        class="form-input"
        rows="3"
        form={@no_form}
        readonly={@locked}
        data-desk-image-part={@name}
        data-desk-image-for={@image_id}
      >{@text}</textarea>
    </div>
    """
  end

  defp part(%{kind: {:languages, texts, other}} = assigns) do
    # Named by its path: `alt` alone could be a field of the document too.
    field = %{
      name: assigns.path,
      title: assigns.part["title"] || assigns.name,
      languages: texts |> Map.keys() |> Enum.sort(),
      format: :plain,
      fallback_chain: []
    }

    # Called by hand with a plain map, as the array and object fields do.
    tabs = %{
      field: field,
      value: texts,
      path: assigns.path,
      readonly: assigns.locked,
      id_base: assigns.id,
      ranked: false,
      attrs: language_attrs(assigns.name, assigns.image_id, assigns.locked)
    }

    assigns = assign(assigns, tabs: tabs, other: other)

    ~H"""
    <div class="editor-field field editor-field-self-titled dk-image-part">
      <FieldActions.menu name={@path} paste={not @locked} />
      {LocalizedTextField.localized_text_field(@tabs)}
      <.shown :if={@other != %{}} path={@path} value={@other} />
    </div>
    """
  end

  defp part(%{kind: {:other, value}} = assigns) do
    assigns = assign(assigns, value: value)

    ~H"""
    <div class="editor-field field dk-image-part">
      <span class="editor-field-label">{@part["title"] || @name}</span>
      <FieldActions.menu name={@path} paste={not @locked} />
      <.shown path={@path} value={@value} />
    </div>
    """
  end

  attr :path, :string, required: true
  attr :value, :any, required: true

  # As `FieldInputs` draws an array or an object it has no input for.
  defp shown(assigns) do
    ~H"""
    <div data-desk-image-shown={@path}>
      <pre style="margin:0;padding:8px 10px;border:1px dashed var(--input);border-radius:6px;font-family:var(--font-mono);font-size:12px;white-space:pre-wrap;word-break:break-word;opacity:0.75;">{Jason.encode!(@value, pretty: true)}</pre>
      <span style="display:block;margin-top:4px;font-size:11px;opacity:0.55;">{gettext("read-only — managed via API")}</span>
    </div>
    """
  end

  # What a language's box is besides a localizedText field's: a part of the
  # image named `alt.nob`, in no form.
  defp language_attrs(name, image_id, locked) do
    fn lang ->
      [
        {"form", @no_form},
        {"readonly", locked},
        {"data-desk-image-part", "#{name}.#{lang}"},
        {"data-desk-image-for", image_id}
      ]
    end
  end

  # How a stored value is drawn: a text in one box, an alt text's languages in
  # a box each (with what no box can hold beside them), or, a value with no box
  # at all, as it is.
  defp kind(_name, value) when is_binary(value), do: {:text, value}
  defp kind(_name, value) when value in [nil, []] or value == %{}, do: {:text, ""}

  defp kind("alt", %{} = value) do
    rest = Map.reject(value, fn {key, _text} -> String.starts_with?(key, "_") end)

    {texts, other} =
      Map.split_with(rest, fn {lang, text} ->
        lang != "" and (is_binary(text) or is_nil(text))
      end)

    cond do
      texts != %{} -> {:languages, texts, other}
      rest == %{} -> {:text, ""}
      true -> {:other, value}
    end
  end

  defp kind(_name, value), do: {:other, value}

  defp decoded(%{} = map), do: map

  defp decoded(text) when is_binary(text) do
    case Jason.decode(text) do
      {:ok, %{} = map} -> map
      _ -> %{}
    end
  end

  defp decoded(_), do: %{}

  @doc "The crop button and the dialog's look, in the desk's tokens."
  def sheet(assigns) do
    ~H"""
    <style>
      .dk .dk-edit fieldset.editor-field > .field-actions { top: -34px; }
      .dk .dk-edit .dk-image-part { margin-top: 32px; }
      .dk .dk-edit .bp-mp-crop { box-sizing: border-box; display: grid; place-items: center; width: 25px; height: 25px; padding: 0; border: 0; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: var(--bark-raised-background); box-shadow: inset 0 0 0 1px var(--bark-base-input); color: var(--bark-base-muted-foreground); cursor: pointer; }
      .dk .dk-edit .bp-mp-crop svg { width: 21px; height: 21px; }
      @media (max-width: 768px) and (pointer: coarse) { .dk .dk-edit .bp-mp-crop { width: 44px; height: 44px; } }
      .dk.dk-crop-layer { position: fixed; z-index: 60; display: grid; place-items: center; grid-template-rows: minmax(0, 1fr); background: color-mix(in srgb, var(--bark-base-background) 65%, transparent); color: var(--bark-base-foreground); font-size: 13px; line-height: 19px; }
      .dk.dk-crop-layer .dk-crop-dialog { box-sizing: border-box; width: min(640px, calc(100% - 24px)); max-height: calc(100% - 24px); display: flex; flex-direction: column; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: var(--bark-base-background); box-shadow: 0 0 0 1px var(--bark-raised-input); }
      .dk.dk-crop-layer .dk-dialog-head { display: flex; align-items: center; justify-content: space-between; padding: 12px 12px 0 20px; }
      .dk.dk-crop-layer h2 { margin: 0; font-size: 13px; line-height: 19px; font-weight: 600; }
      .dk.dk-crop-layer .dk-dialog-close { display: grid; place-items: center; width: 25px; height: 25px; padding: 0; border: 0; border-radius: var(--bark-corner); corner-shape: var(--bark-knit); background: none; color: var(--bark-base-muted-foreground); cursor: pointer; }
      .dk.dk-crop-layer .dk-dialog-close:hover { background: var(--bark-base-muted-hover); color: var(--bark-base-foreground); }
      .dk.dk-crop-layer .dialog-body { padding: 8px 20px; overflow: auto; }
      .dk.dk-crop-layer .label { font-weight: 500; margin: 32px 0 4px; }
      .dk.dk-crop-layer .muted { max-width: 464px; margin: 0; color: var(--bark-base-muted-foreground); }
      .dk.dk-crop-layer .hotspot-tool { position: relative; margin: 12px 0 28px; display: flex; justify-content: center; padding: 12px; background: repeating-conic-gradient(var(--bark-raised-selected) 0 25%, var(--bark-base-background) 0 50%) 0 0 / 16px 16px; box-shadow: inset 0 0 0 1px var(--bark-base-border); }
      .dk.dk-crop-layer .hotspot-tool > svg { max-width: 100%; height: auto; overflow: visible; user-select: none; }
      .dk.dk-crop-layer .crop-dim { fill: color-mix(in srgb, light-dark(var(--bark-raised-foreground), var(--bark-raised-background)) 50%, transparent); }
      .dk.dk-crop-layer .crop-area { fill: transparent; cursor: move; }
      .dk.dk-crop-layer .crop-rect { fill: none; stroke: color-mix(in srgb, light-dark(var(--bark-raised-background), var(--bark-raised-foreground)) 65%, transparent); stroke-width: 1; pointer-events: none; outline: none; }
      .dk.dk-crop-layer .hotspot { fill: transparent; stroke: color-mix(in srgb, light-dark(var(--bark-raised-background), var(--bark-raised-foreground)) 65%, transparent); stroke-width: 1; cursor: move; outline: none; }
      .dk.dk-crop-layer .hotspot-tool:is(:has(.crop-area:hover), :has(.handle-hit[data-handle^=crop]:hover), [data-dragging=crop]) .crop-rect,
      .dk.dk-crop-layer .hotspot-tool:is(:has(.hotspot:hover), :has(.handle-hit[data-handle=hotspotHandle]:hover), [data-dragging=hotspot]) .hotspot { stroke: light-dark(var(--bark-raised-background), var(--bark-raised-foreground)); }
      .dk.dk-crop-layer .crop-rect:focus-visible, .dk.dk-crop-layer .hotspot:focus-visible { stroke: var(--bark-base-ring-border); stroke-width: 2; }
      .dk.dk-crop-layer :is(.hotspot-handle, .crop-handle) { fill: light-dark(var(--bark-raised-background), var(--bark-raised-foreground)); stroke: light-dark(var(--bark-raised-foreground), var(--bark-raised-background)); stroke-width: 1; }
      .dk.dk-crop-layer :is(.crop-rect, .hotspot, .hotspot-handle, .crop-handle, .hotspot-guides line) { vector-effect: non-scaling-stroke; }
      .dk.dk-crop-layer .hotspot-tool:has(.hotspot:focus-visible) .hotspot-handle, .dk.dk-crop-layer .hotspot-tool:has(.crop-rect:focus-visible) .crop-handle { stroke: var(--bark-base-ring-border); }
      .dk.dk-crop-layer .handle-hit { fill: transparent; }
      .dk.dk-crop-layer .hotspot-guides { stroke: var(--bark-base-foreground); stroke-opacity: 0.2; stroke-width: 1; stroke-dasharray: 3 3; pointer-events: none; }
      .dk.dk-crop-layer .handle-grab { display: none; fill: transparent; }
      .dk.dk-crop-layer [data-handle="hotspotHandle"], .dk.dk-crop-layer [data-handle="crop-topLeft"], .dk.dk-crop-layer [data-handle="crop-bottomRight"] { cursor: nwse-resize; }
      .dk.dk-crop-layer [data-handle="crop-top"], .dk.dk-crop-layer [data-handle="crop-bottom"] { cursor: ns-resize; }
      .dk.dk-crop-layer [data-handle="crop-left"], .dk.dk-crop-layer [data-handle="crop-right"] { cursor: ew-resize; }
      .dk.dk-crop-layer [data-handle="crop-topRight"], .dk.dk-crop-layer [data-handle="crop-bottomLeft"] { cursor: nesw-resize; }
      .dk.dk-crop-layer .crop-size { opacity: 0; transition: opacity 0.15s; }
      .dk.dk-crop-layer .hotspot-tool:is(:has(.crop-area:hover), :has(.handle-hit[data-handle^=crop]:hover), :has(.crop-rect:focus-visible), [data-dragging=crop]) .crop-size { opacity: 1; }
      .dk.dk-crop-layer .crop-size rect { fill: var(--bark-base-ring-border); }
      .dk.dk-crop-layer .crop-size text { fill: var(--bark-raised-background); font-size: 10px; font-weight: 500; }
      .dk.dk-crop-layer .crop-previews { display: grid; grid-template-columns: repeat(4, 1fr); gap: 8px; margin-bottom: 12px; align-items: start; }
      .dk.dk-crop-layer .crop-previews[hidden] { display: none; }
      .dk.dk-crop-layer .crop-previews figure { margin: 0; }
      .dk.dk-crop-layer .crop-previews figcaption { font-size: 13px; font-weight: 600; margin-bottom: 6px; }
      .dk.dk-crop-layer .crop-preview { position: relative; overflow: hidden; background: repeating-conic-gradient(var(--bark-raised-selected) 0 25%, var(--bark-base-background) 0 50%) 0 0 / 16px 16px; outline: 1px solid var(--bark-base-border); outline-offset: -1px; }
      .dk.dk-crop-layer .crop-preview img { position: absolute; max-width: none; }
      @media (max-width: 599px) and (pointer: coarse) { .dk.dk-crop-layer .handle-grab { display: inline; } }
    </style>
    """
  end
end
