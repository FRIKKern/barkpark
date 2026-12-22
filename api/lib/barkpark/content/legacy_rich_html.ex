defmodule Barkpark.Content.LegacyRichHtml do
  @moduledoc """
  The HTML a Classic rich text editor draws for a stored HTML string, the
  legacy richText value that is not Portable Text (task-b11051e39ebe3a30).

  The editor puts its value in the page with `innerHTML`, so a string the API
  or an import wrote reached the Studio as it was stored: a `javascript:`
  anchor, or an `<img onerror>` that runs as the page is drawn. Portable Text
  is drawn through `Content.LinkHref` (task-e1584dc1f1516991); this draws the
  string the same way.

  It is for drawing only. The form posts the stored string, so the value keeps
  its bytes until someone edits the field.

  The string is scrubbed by `PortableDoc.HtmlSanitizer` with its editor
  policy, on the parsed tree, to a fixed point (#28402 review):

    * the reader's rules: only the elements and attributes the Paper
      renderer writes, no `on…` handler, no script address;
    * no form control (`input`, `button`, `label`, `fieldset`, `legend`;
      `select`, `textarea` and `form` are always dropped). The copy is drawn
      inside `#editor-form`, so a stored `<input name="doc[title]">` would
      post a value for another field;
    * no `style`, so a stored link cannot cover the Studio;
    * no `id` or `name`: inside the form a stored `<img name="getAttribute">`
      or `<span id="bp-rt-hidden-…">` would shadow the form's, the
      document's or a later field's own names;
    * `strike`, which the editor's strikethrough writes, is kept;
    * every `href` is judged by `LinkHref.allowed?/1`. A refused one is
      kept as `data-refused-href`, with its address: the anchor draws as its
      words, and an edit of the field posts the address back inert, never
      as a link.

  A field that holds Portable Text reaches the editor as an HTML string too,
  the one `PortableText.to_html/1` makes. The scrub takes off the attributes
  that name a custom block, an inline object or a mark, and the editor then
  posted each as plain words: one word typed in the text lost them all
  (task-80969198796a51dd). `for_editor/3` does not let them through. It draws
  such a field from its stored blocks, as a rich text in an object is drawn,
  and uses the string only for the words in it.

  A stored string that can be Portable Text (`Content.HtmlString`) is drawn from
  its blocks too, so what the person edits is what the save writes. One that
  cannot be is not drawn here: Studio shows it as a long text
  (`BarkparkWeb.Studio.EditorSchema`), or an edit would lose what the scrub and
  the blocks leave out (task-17e71e1567aa0ab3).
  """

  alias Barkpark.Content.Forms.HtmlStrings
  alias Barkpark.Content.HtmlString
  alias Barkpark.Content.LinkHref
  alias Barkpark.Content.PortableText
  alias Barkpark.PortableDoc.HtmlSanitizer

  @doc "The HTML the editor draws for a stored string. Any other value is returned as it is."
  @spec for_editor(term()) :: term()
  def for_editor(html) when is_binary(html),
    do: HtmlSanitizer.sanitize(html, editor: true, href_allowed?: &drawable?/1)

  def for_editor(other), do: other

  @doc """
  `for_editor/1` for a field whose stored value is `stored`. When that is
  Portable Text and `html` holds more than plain markup, the HTML is made by
  `PortableText.to_html/1`: from `stored` itself when `html` is its drawing,
  else (words not saved yet) from `html` read against `stored`. An object is
  taken from `stored` by its `_key`, never from `html`, every value is
  escaped, and an address is judged by `LinkHref`. Nothing of `html` reaches
  the page but its text and the markup `to_html/1` writes.
  """
  @spec for_editor(term(), term(), map() | nil) :: term()
  def for_editor(html, stored, field) when is_binary(html) and is_list(stored) do
    cond do
      # A tag with a `data-…` attribute. Without one the scrub loses nothing.
      not Regex.match?(~r/<[^<>]*\sdata-/, html) or not PortableText.value?(stored) ->
        for_editor(html)

      html == PortableText.to_html(stored) ->
        html

      true ->
        html |> PortableText.from_html(stored, field: field) |> PortableText.to_html()
    end
  end

  # The stored string itself, not words typed over it.
  def for_editor(html, html, %{} = field) when is_binary(html) do
    with true <- HtmlStrings.string?(field, html),
         {:ok, blocks} <- HtmlString.blocks(html, field) do
      # Nothing is stored that a link's `data-pt-def` could name yet.
      blocks |> PortableText.to_html() |> String.replace(~r/ data-pt-def="[^"]*"/, "")
    else
      _ -> for_editor(html)
    end
  end

  def for_editor(html, _stored, _field), do: for_editor(html)

  # An empty address is drawn as before, as the Portable Text path draws it.
  defp drawable?(href), do: href == "" or LinkHref.allowed?(href)
end
