defmodule BarkparkWeb.EditorDay do
  @moduledoc """
  An editor's page in Studio for the tests of an editor's day: a type and a
  document of their own, opened in the desk or the classic view, and posts
  that are the ones a browser sends.

  A post is the drawn form with every value as a browser holds it (`posted/2`):
  a line box has no line breaks, a text area drops a first one, a select with
  no chosen option stands on its first one, a tick posts its value. The
  changed input is put on top. These are the browser's own rules.

  A rich text's input is in a `phx-update="ignore"` wrapper, which the test's
  page keeps as it was first drawn. A browser's input holds what was typed in
  it since, or what the server pushed to its editor (`bp:rt-remote`), and the
  post says which push the editor shows (`_bp_rt_seen[]`). `posted/2` does the
  same for an editor left alone after each change, as bp-rt-remote.js does
  once nobody types. Another case that rests on the page's script is not shown
  here.
  """
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Content}

  @dataset "production"
  @endpoint BarkparkWeb.Endpoint

  def dataset, do: @dataset

  @doc "A type with `fields` and one document of it; the map the others take."
  def day(fields, content, opts \\ []) do
    n = System.unique_integer([:positive])
    type = "day#{n}"
    schema(type, fields, opts)
    id = "#{type}-1"

    {:ok, _} =
      Content.upsert_document(
        type,
        %{
          "doc_id" => "drafts." <> id,
          "title" => Keyword.get(opts, :title, "T"),
          "content" => content
        },
        @dataset,
        source: :api
      )

    raw = "day-" <> Ecto.UUID.generate()
    workspace_id = Barkpark.TenancyFixtures.default_workspace_id!()
    {:ok, _} = Auth.create_token(raw, "day", @dataset, ~w(read write publish), workspace_id)
    %{type: type, id: id, token: raw}
  end

  def schema(type, fields, opts \\ []) do
    {:ok, _} =
      Content.upsert_schema(
        Map.merge(
          %{"name" => type, "title" => "Day", "visibility" => "public", "fields" => fields},
          Keyword.get(opts, :schema, %{})
        ),
        @dataset
      )
  end

  def open(c, view, id \\ nil) do
    id = id || c.id
    path = if view == :desk, do: "_desk/#{c.type};#{id}", else: "#{c.type}/#{id}"

    conn =
      Plug.Test.init_test_session(BarkparkWeb.ConnCase.scoped_conn(), %{"api_token" => c.token})

    {:ok, page, _html} =
      live(conn, BarkparkWeb.ConnCase.scoped_studio("/d/#{@dataset}/studio/#{path}"),
        on_error: :warn
      )

    Map.merge(c, %{page: page, id: id})
  end

  @doc "The draft, else the published document."
  def doc(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, @dataset)
    doc
  end

  def stored(c), do: doc(c).content

  @doc "One input changed, everything else as the page holds it; then the stored content."
  def edit(c, name, value, also \\ %{}) do
    post = c |> posted(name) |> deep_merge(also) |> deep_merge(decoded(name, value))
    typed(c, name, value)
    c.page |> form("#editor-form") |> render_change(post)
    stored(c)
  end

  @doc "The drawn form's values that a browser holds otherwise than the page states them."
  def posted(c, name) do
    form = drawn_form(c)

    form
    |> browser_values()
    |> deep_merge(texts(c, form))
    |> Map.put("_target", target(name))
  end

  defp drawn_form(c) do
    c.page |> render() |> LazyHTML.from_document() |> LazyHTML.query("#editor-form")
  end

  # What the inputs in ignored wrappers hold now, and the number of the newest
  # push for each text inside an object or a row.
  defp texts(c, form) do
    wrappers = wrappers(form)
    held = take_pushed(c.page, held(c.page), wrappers)
    Process.put({__MODULE__, c.page.pid}, held)

    values =
      for {name, {wrapper, value}} <- held.values,
          wrapper != nil and wrappers[name] == wrapper,
          reduce: %{} do
        acc -> deep_merge(acc, decoded(name, value))
      end

    inside =
      form |> LazyHTML.query("[data-pt-subfield]") |> LazyHTML.attribute("data-pt-subfield")

    if held.last == 0 or inside == [],
      do: values,
      else: Map.put(values, "_bp_rt_seen", Enum.map(inside, &"#{&1}|#{held.last}"))
  end

  defp typed(c, name, value) do
    case wrappers(drawn_form(c)) do
      %{^name => wrapper} when is_binary(value) ->
        held = held(c.page)
        values = Map.put(held.values, name, {wrapper, value})
        Process.put({__MODULE__, c.page.pid}, %{held | values: values})

      _ ->
        :ok
    end
  end

  defp held(page), do: Process.get({__MODULE__, page.pid}) || %{last: 0, values: %{}}

  # Input name => the id of the ignored wrapper it is in. A wrapper drawn anew
  # has another id, and its input holds what is drawn.
  defp wrappers(form) do
    for wrapper <- LazyHTML.query(form, "[phx-update=ignore][id]"),
        input <- LazyHTML.query(wrapper, "input[type=hidden][name]"),
        String.starts_with?(attr(input, "name"), "doc["),
        into: %{},
        do: {attr(input, "name"), attr(wrapper, "id")}
  end

  defp take_pushed(%{proxy: {ref, _topic, _}} = page, held, wrappers) do
    receive do
      {^ref, {:push_event, "bp:rt-remote", payload}} ->
        held =
          for {name, %{seq: seq, html: html}} <- Map.get(payload, :values, %{}), reduce: held do
            held ->
              values = Map.put(held.values, name, {wrappers[name], html})
              %{last: max(held.last, seq), values: values}
          end

        take_pushed(page, held, wrappers)
    after
      0 -> held
    end
  end

  def press(c, event, params) do
    BarkparkWeb.EditorPost.press(c.page, event, params)
    stored(c)
  end

  def row(c, action, field, index, more \\ %{}) do
    press(
      c,
      "array_op",
      Map.merge(
        %{
          "action" => action,
          "field" => field,
          "path" => "doc[#{field}]",
          "index" => to_string(index)
        },
        more
      )
    )
  end

  @doc "The names of the inputs the page draws, for a test that must see one."
  def names(c) do
    c.page
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query("#editor-form [name]")
    |> Enum.map(&attr(&1, "name"))
    |> Enum.uniq()
  end

  @doc "What differs between two contents, as `path: before -> after`."
  def diff(a, b, path \\ "")
  def diff(same, same, _path), do: []

  def diff(%{} = a, %{} = b, path) do
    for k <- Enum.uniq(Map.keys(a) ++ Map.keys(b)), d <- diff_key(a, b, k, path), do: d
  end

  def diff(a, b, path) when is_list(a) and is_list(b) and length(a) == length(b) do
    a
    |> Enum.zip(b)
    |> Enum.with_index()
    |> Enum.flat_map(fn {{x, y}, i} -> diff(x, y, "#{path}[#{i}]") end)
  end

  def diff(a, b, path), do: ["#{path}: #{inspect(a)} -> #{inspect(b)}"]

  defp diff_key(a, b, k, path) do
    case {Map.fetch(a, k), Map.fetch(b, k)} do
      {{:ok, x}, {:ok, y}} -> diff(x, y, "#{path}.#{k}")
      {{:ok, x}, :error} -> ["#{path}.#{k}: #{inspect(x)} -> GONE"]
      {:error, {:ok, y}} -> ["#{path}.#{k}: (none) -> #{inspect(y)}"]
    end
  end

  # A name that ends in a bracket is split as the socket splits it; one that
  # ends in a dotted part stays whole.
  defp target(name) do
    if String.ends_with?(name, "]"),
      do: name |> String.split(["[", "]["]) |> Enum.map(&String.trim_trailing(&1, "]")),
      else: [name]
  end

  def decoded(name, values) when is_list(values), do: deep(for value <- values, do: {name, value})
  def decoded(name, value), do: deep([{name, value}])

  defp deep(pairs), do: pairs |> URI.encode_query() |> Plug.Conn.Query.decode()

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
          do: {attr(el, "name"), el |> LazyHTML.text() |> String.replace("\r\n", "\n")}

    Enum.reduce(lines ++ areas, %{}, fn {name, value}, acc ->
      deep_merge(acc, decoded(name, value))
    end)
  end

  defp in_box("date", v), do: if(Regex.match?(~r/^\d{4}-\d{2}-\d{2}$/, v), do: v, else: "")
  defp in_box("number", v), do: if(Regex.match?(~r/^-?[\d.]+(e[+-]?\d+)?$/i, v), do: v, else: "")

  defp in_box("color", v),
    do: if(Regex.match?(~r/^#[0-9a-fA-F]{6}$/, v), do: String.downcase(v), else: "#000000")

  defp in_box(type, v) when type in ["url", "email"],
    do: v |> String.replace(["\r", "\n"], "") |> String.trim()

  defp in_box(type, v) when type in ["text", "search", "tel", "password"],
    do: String.replace(v, ["\r", "\n"], "")

  defp in_box(_type, v), do: v

  defp attr(el, name), do: el |> LazyHTML.attribute(name) |> List.first()

  def deep_merge(%{} = a, %{} = b), do: Map.merge(a, b, fn _k, x, y -> deep_merge(x, y) end)
  def deep_merge(_a, b), do: b
end
