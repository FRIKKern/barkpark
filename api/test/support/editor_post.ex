defmodule BarkparkWeb.EditorPost do
  @moduledoc """
  A post of the Studio editor form sent by hand in a test, as the page's own
  form sends it: naming the document the form on the page was drawn for
  (`BarkparkWeb.Studio.StudioLive.PostIdentity`, task-8908b6e031268f77).

  The server writes nothing for a post without that name. A test that sends
  `autosave` or `save` by event name, to test something else about the save,
  sends it through here. So does a test that sends a press that writes the
  document (`press/4`, `press_on/3`): in the browser the page's script puts
  the form's mark on the pressed control (`bp-array-focus.js`). The
  document's actions (Publish, Delete, a dialog's confirm) are such presses
  too (task-176bd529276ff8b3).

  The name is read from the rendered page, never from the socket: a form
  that does not carry it, or an event built without it, must fail the test
  that sends it. With no editor form on the page there is nothing to read
  and `marks/1` raises. A post that was on its way before the form went
  takes the marks read while the form was there (`named/3`).
  """

  import Phoenix.LiveViewTest

  alias BarkparkWeb.Studio.StudioLive.PostIdentity

  @doc """
  What the editor form on `view`'s page carries: the form tag's value and
  its last child's, under their params keys. Raises when the page has no
  editor form or the form has no name.
  """
  def marks(view) do
    html = render(view)

    with [_, form] <- Regex.run(~r/<form\b([^>]*\sid="editor-form"[^>]*)>/, html),
         [_, attr] <- Regex.run(~r/\sphx-value-_bp_doc="([^"]*)"/, form),
         [_, last] <-
           Regex.run(~r/<input\b[^>]*\sname="_bp_doc_end"[^>]*\svalue="([^"]*)"/, html) do
      %{PostIdentity.key() => unescape(attr), PostIdentity.end_key() => unescape(last)}
    else
      _ ->
        raise ArgumentError,
              "the page has no #editor-form that names its document " <>
                "(phx-value-_bp_doc on the form, _bp_doc_end as its last child)"
    end
  end

  @doc "`params` as the form on the page sends them; `marks` from an earlier `marks/1`."
  def named(view, params \\ %{}, marks \\ nil) when is_map(params),
    do: Map.merge(marks || marks(view), params)

  @doc "A `phx-change` of the editor form."
  def change(view, params), do: render_change(view, "autosave", named(view, params))

  @doc "A `phx-submit` of the editor form."
  def submit(view, params \\ %{}), do: render_submit(view, "save", named(view, params))

  @doc "`autosave` or `save` pushed as a hook pushes it."
  def hook(view, event, params, marks \\ nil) when event in ["autosave", "save"],
    do: render_hook(view, event, named(view, params, marks))

  @doc "`save` sent as a click sends it."
  def click(view, params, marks \\ nil),
    do: render_click(view, "save", named(view, params, marks))

  @doc """
  An event that writes the open document without posting the form
  (`array_op`, `slug-generate`, the old pickers' events), sent by name as
  the page's script sends it: with the form's own mark on it.
  """
  def press(view, event, params \\ %{}, marks \\ nil) when is_binary(event),
    do: render_click(view, event, Map.merge(doc(view, marks), params))

  @doc """
  An event a hook pushes from script (the rich-text editor's `pt-*`, a field
  canvas's `field-block-ops`), with the page's mark in its payload as the
  hook puts it there.
  """
  def push(view, event, params \\ %{}, marks \\ nil) when is_binary(event),
    do: render_hook(view, event, Map.merge(doc(view, marks), params))

  @doc "The same press on a control of the page: an `element/3` of `view`."
  def press_on(view, %Phoenix.LiveViewTest.Element{} = control, marks \\ nil),
    do: render_click(control, doc(view, marks))

  @doc """
  The mark a press on `view`'s page carries, as the page's script reads it:
  the editor form's, else the page's own copy (`#bp-doc`: a sheet or a paper
  has no editor form). Raises when the page has neither.
  """
  def mark(view) do
    html = render(view)

    with nil <- Regex.run(~r/<form\b[^>]*\sid="editor-form"[^>]*>/, html),
         [_, attr] <- Regex.run(~r/<span\b[^>]*\sid="bp-doc"[^>]*\sdata-bp-doc="([^"]*)"/, html) do
      %{PostIdentity.key() => unescape(attr)}
    else
      [_form] -> Map.take(marks(view), [PostIdentity.key()])
      nil -> raise ArgumentError, "the page names no open document (#editor-form or #bp-doc)"
    end
  end

  @doc """
  The page's HTML without the three messages every editor form carries for the
  page's script to show (`data-bp-too-large`, `-stale`, `-stopped`;
  bp-large-form.js). They say "Not saved" on a form where all is saved, so a
  test that looks for those words in the whole page reads this. Everything else
  stays, also the words in other attributes. Raises when the page has a form
  that does not carry them: then this is no longer the way to read it.
  """
  def without_script_messages(html) when is_binary(html) do
    messages = ~r/\sdata-bp-(?:too-large|stale|stopped)="[^"]*"/

    forms = length(Regex.scan(~r/<form\b[^>]*\sid="editor-form"/, html))
    count = length(Regex.scan(messages, html))

    if forms == 0 or count != 3 * forms do
      raise ArgumentError, "#{forms} editor forms on the page, with #{count} messages, not 3 each"
    end

    Regex.replace(messages, html, "")
  end

  # The form's mark alone: a press reads the form tag, not its last child.
  defp doc(_view, %{} = marks), do: Map.take(marks, [PostIdentity.key()])
  defp doc(view, nil), do: mark(view)

  defp unescape(value) do
    value
    |> String.replace("&quot;", ~s("))
    |> String.replace("&#39;", "'")
    |> String.replace("&lt;", "<")
    |> String.replace("&gt;", ">")
    |> String.replace("&amp;", "&")
  end
end
