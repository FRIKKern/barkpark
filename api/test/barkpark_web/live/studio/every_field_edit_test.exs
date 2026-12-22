defmodule BarkparkWeb.Studio.EveryFieldEditTest do
  @moduledoc """
  task-d044767b9fb2b1f4 without a browser: an editor changes one field, and
  nothing else in the stored document changes. The document and the edits are
  `BarkparkWeb.EveryField`'s, as in `every_field_browser_test.exs`; here each
  edit is the post the page would send: the drawn form, each value as a browser
  holds it, and the one that was changed.

  Not here, because only the page's scripts know what they write: an image's
  own fields, and undo.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Content}
  alias BarkparkWeb.{EditorPost, EveryField}

  @dataset "production"

  @moduletag timeout: 300_000, ownership_timeout: 300_000
  # FIRST RUN: in the browser job.
  @moduletag :studio_browser

  setup do
    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "every_target",
          "title" => "Target",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    for n <- 1..2 do
      attrs = %{"doc_id" => "every-target-#{n}", "title" => "Target #{n}", "content" => %{}}
      {:ok, _} = Content.create_document("every_target", attrs, @dataset)
    end

    type = "every_#{System.unique_integer([:positive])}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Every field",
          "visibility" => "public",
          "fields" => EveryField.schema_fields()
        },
        @dataset
      )

    raw = "every-field-" <> Ecto.UUID.generate()
    workspace_id = Barkpark.TenancyFixtures.default_workspace_id!()

    {:ok, _} =
      Auth.create_token(raw, "every field", @dataset, ~w(read write publish), workspace_id)

    {:ok, type: type, token: raw}
  end

  for view <- [:desk, :classic] do
    for part <- EveryField.parts() do
      test "one edit changes one thing, #{part}, #{view}", c do
        view = unquote(view)
        id = create(c, "edits-#{view}")
        page = open(c, view, id)

        {wrong, _} =
          for %{only: only, act: %{do: act}} = edit <- EveryField.edits(unquote(part)),
              only in [nil, view] and act != "alt",
              reduce: {[], stored(c, id)} do
            {wrong, was} ->
              want = EveryField.want(was, edit)
              said = send_edit_safely(page, edit)
              now = stored(c, id)
              lines = said ++ EveryField.differences(want, now)
              {if(lines == [], do: wrong, else: [{edit.what, lines} | wrong]), now}
          end

        report(view, Enum.reverse(wrong) ++ publish(c, id, page, "published after the edits"))
      end
    end

    test "opened and published with no change, #{view}", c do
      view = unquote(view)
      id = create(c, "untouched-#{view}")
      page = open(c, view, id)
      report(view, publish(c, id, page, "opened and published, no change"))
    end
  end

  defp report(view, wrong) do
    for {what, lines} <- wrong,
        do: IO.puts("\n== #{view}, no browser: #{what}\n  #{Enum.join(lines, "\n  ")}")

    assert Enum.map(wrong, &elem(&1, 0)) == []
  end

  defp publish(c, id, page, what) do
    was = stored(c, id)
    EditorPost.press(page, "publish")

    case Content.get_document(id, c.type, @dataset) do
      {:ok, doc} ->
        lines = EveryField.differences(was, Map.put(doc.content, "title", doc.title))
        if lines == [], do: [], else: [{what, lines}]

      _ ->
        said =
          for el <-
                page
                |> render()
                |> LazyHTML.from_document()
                |> LazyHTML.query("[role=alert], .field-errors, .save-state-text, .error"),
              do: el |> LazyHTML.text() |> String.trim()

        [{what, ["not published" | said]}]
    end
  end

  defp create(c, name) do
    id = "#{c.type}-#{name}"

    attrs = %{
      "doc_id" => "drafts." <> id,
      "title" => EveryField.title(),
      "content" => EveryField.content()
    }

    {:ok, _} = Content.upsert_document(c.type, attrs, @dataset, source: :api)
    id
  end

  defp open(c, view, id) do
    path = if view == :desk, do: "_desk/#{c.type};#{id}", else: "#{c.type}/#{id}"
    conn = Plug.Test.init_test_session(scoped_conn(), %{"api_token" => c.token})

    {:ok, page, _html} =
      live(conn, scoped_studio("/d/#{@dataset}/studio/#{path}"), on_error: :warn)

    page
  end

  defp stored(c, id) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, id, @dataset)
    Map.put(doc.content, "title", doc.title)
  end

  # FIRST RUN: an edit that cannot be made is listed, and the rest go on.
  defp send_edit_safely(page, edit) do
    send_edit(page, edit)
    []
  rescue
    e -> ["not made: #{e |> Exception.message() |> String.slice(0, 300)}"]
  end

  # ── the post ──────────────────────────────────────────────────────────────

  defp send_edit(page, %{act: %{do: "press", name: name} = act, path: [field]}) do
    params = %{"action" => act.action, "field" => field, "path" => name}
    params = if act.index, do: Map.put(params, "index", to_string(act.index)), else: params
    EditorPost.press(page, "array_op", params)
  end

  defp send_edit(page, %{act: %{do: "tag", name: name, text: text}, path: [field]}) do
    params = %{"action" => "add_tag", "field" => field, "path" => name, "value" => text}
    EditorPost.press(page, "array_op", params)
  end

  defp send_edit(page, %{act: %{name: name} = act}) do
    html = page |> render() |> LazyHTML.from_document()
    form = LazyHTML.query(html, "#editor-form")
    name = if act.do == "tick", do: name <> "[]", else: name

    post =
      form
      |> browser_values()
      |> deep_merge(decoded(name, changed(act, html, form)))
      |> Map.put("_target", target(name))

    page |> form("#editor-form") |> render_change(post)
  end

  defp changed(%{do: "type"} = act, _html, form), do: held(form, act.name) <> act.text
  defp changed(%{do: "check", on: on}, _html, _form), do: to_string(on)
  defp changed(%{do: "moment"}, _html, _form), do: "2026-03-04T04:06:00Z"
  defp changed(%{do: "reference"}, _html, _form), do: "every-target-2"

  # The ticked boxes in the page's order, after the list's own empty value.
  defp changed(%{do: "tick"} = act, _html, form) do
    boxes = LazyHTML.query(form, ~s(input[type="checkbox"]))

    ticked =
      for box <- boxes,
          attr(box, "name") == act.name <> "[]",
          attr(box, "value") == act.text or LazyHTML.attribute(box, "checked") != [],
          do: attr(box, "value")

    ["" | ticked]
  end

  # What the editor drew, with the word typed.
  defp changed(%{do: "rich"} = act, html, form) do
    id = form |> named(act.name) |> attr("id")

    drawn =
      html
      |> LazyHTML.query("bp-rich-text-editor")
      |> Enum.find(&(attr(&1, "data-bridge-target") == id))
      |> attr("value")

    assert drawn =~ act.find
    String.replace(drawn, act.find, act.find <> act.text, global: false)
  end

  defp changed(%{text: text}, _html, _form), do: text

  # A name that ends in a bracket is split as the socket splits it; one that
  # ends in a dotted part stays whole.
  defp target(name) do
    if String.ends_with?(name, "]"),
      do: name |> String.split(["[", "]["]) |> Enum.map(&String.trim_trailing(&1, "]")),
      else: [name]
  end

  defp decoded(name, values) when is_list(values),
    do: deep(for value <- values, do: {name, value})

  defp decoded(name, value), do: deep([{name, value}])

  defp deep(pairs), do: pairs |> URI.encode_query() |> Plug.Conn.Query.decode()

  # Every value a browser would hold otherwise than the page states it: a line
  # box has no line breaks, a text area drops a first one and has no carriage
  # returns, a date box holds a date or nothing, a colour is lower case.
  defp browser_values(form) do
    lines =
      for el <- LazyHTML.query(form, "input[name]"),
          LazyHTML.attribute(el, "disabled") == [],
          value = attr(el, "value") || "",
          kept = in_box(attr(el, "type") || "text", value),
          kept != value,
          do: {attr(el, "name"), kept}

    areas =
      for el <- LazyHTML.query(form, "textarea[name]"),
          LazyHTML.attribute(el, "disabled") == [],
          do: {attr(el, "name"), area(el)}

    Enum.reduce(lines ++ areas, %{}, fn {name, value}, acc ->
      deep_merge(acc, decoded(name, value))
    end)
  end

  defp held(form, name) do
    case named(form, name) do
      nil -> flunk("no input #{name} on the page")
      el -> if LazyHTML.tag(el) == ["textarea"], do: area(el), else: line(el)
    end
  end

  defp line(el), do: in_box(attr(el, "type") || "text", attr(el, "value") || "")
  defp area(el), do: el |> LazyHTML.text() |> String.replace("\r\n", "\n")

  defp named(form, name) do
    form
    |> LazyHTML.query("input[name], textarea[name], select[name]")
    |> Enum.filter(&(attr(&1, "name") == name))
    |> List.last()
  end

  defp in_box("datetime-local", v) do
    if Regex.match?(~r/^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}(:\d{2}(\.\d{1,3})?)?$/, v),
      do: v,
      else: ""
  end

  defp in_box("date", v), do: if(Regex.match?(~r/^\d{4}-\d{2}-\d{2}$/, v), do: v, else: "")

  defp in_box("number", v), do: if(Regex.match?(~r/^-?[\d.]+(e[+-]?\d+)?$/i, v), do: v, else: "")

  defp in_box("color", v),
    do: if(Regex.match?(~r/^#[0-9a-fA-F]{6}$/, v), do: String.downcase(v), else: "#000000")

  defp in_box(type, v) when type in ["text", "search", "url", "tel", "email", "password"],
    do: String.replace(v, ["\r", "\n"], "")

  defp in_box(_type, v), do: v

  defp attr(nil, _name), do: nil
  defp attr(el, name), do: el |> LazyHTML.attribute(name) |> List.first()

  defp deep_merge(%{} = a, %{} = b), do: Map.merge(a, b, fn _k, x, y -> deep_merge(x, y) end)
  defp deep_merge(_a, b), do: b
end
