defmodule BarkparkWeb.Studio.EveryFieldBrowserTest do
  @moduledoc """
  task-d044767b9fb2b1f4, in Chrome: an editor changes one field, and nothing
  else in the stored document changes. One document with every kind of field
  (`BarkparkWeb.EveryField`), one edit at a time, in the desk and in the
  classic view, and the whole document is compared after each.

  A failure lists every edit that lost or changed something, and what.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, Tenancy}
  alias BarkparkWeb.EveryField

  @dataset "production"

  unless System.get_env("BP_STUDIO_BROWSER_TEST") == "1" do
    @moduletag skip: "Set BP_STUDIO_BROWSER_TEST=1 and install Playwright to run the browser test"
  end

  @moduletag timeout: 300_000, ownership_timeout: 300_000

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

    for {n, title} <- [{1, "First target"}, {2, "Second target"}] do
      attrs = %{"doc_id" => "every-target-#{n}", "title" => title, "content" => %{}}
      {:ok, _} = Content.create_document("every_target", attrs, @dataset)
      {:ok, _} = Content.publish_document("every-target-#{n}", "every_target", @dataset)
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
    workspace_id = Tenancy.get_default_workspace().id

    {:ok, _} =
      Auth.create_token(raw, "every field", @dataset, ~w(read write publish), workspace_id)

    server = start_supervised!({Bandit, plug: @endpoint, ip: {127, 0, 0, 1}, port: 0})
    assert {:ok, {_, port}} = ThousandIsland.listener_info(server)

    browser =
      Port.open({:spawn_executable, System.find_executable("node")}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: [Path.expand("../../../support/every_field_browser.mjs", __DIR__)]
      ])

    send_line(browser, %{origin: "http://localhost:#{port}", cookies: cookies(raw)})
    {:ok, browser: browser, type: type, token: raw}
  end

  for view <- [:desk, :classic] do
    for part <- EveryField.parts() do
      @tag :studio_browser
      test "one edit changes one thing, #{part}, #{view}", c do
        report(c, edits(c, unquote(view), unquote(part)))
      end
    end

    @tag :studio_browser
    test "no edit, two at once, and loaded again in the middle, #{view}", c do
      view = unquote(view)

      report(
        c,
        open_and_publish(c, view) ++
          edit_and_publish(c, view) ++ two_at_once(c, view) ++ reload_in_the_middle(c, view)
      )
    end
  end

  defp report(c, wrong) do
    send_line(c.browser, %{do: "close"})
    assert Enum.map(wrong, &elem(&1, 0)) == []
  end

  # Printed at once, so a run that is stopped has said what it saw.
  defp wrong(_what, [], _page), do: []

  defp wrong(what, lines, page) do
    IO.puts("\n== #{what}\n  #{Enum.join(lines, "\n  ")}\n  the page: #{page}")
    [{what, lines}]
  end

  # ── what the editor does ──────────────────────────────────────────────────

  defp edits(c, view, part) do
    id = create(c, "edits-#{view}")
    open(c, view, id)

    {found, now} =
      for %{only: only} = edit <- EveryField.edits(part),
          only in [nil, view],
          reduce: {[], stored(c, id)} do
        {found, was} ->
          {lines, page, now} = step(c, id, edit.act, EveryField.want(was, edit))
          {found ++ wrong("#{view}: #{edit.what}", lines, page), now}
      end

    undone = if view == :desk and part == :fields, do: undo(c, id, now), else: []
    found ++ undone
  end

  defp undo(c, id, was) do
    typed = Map.update!(was, "probe", &(&1 <> "XX"))
    {a, page_a, _} = step(c, id, %{do: "type", name: "doc[probe]", text: "XX"}, typed)
    {b, page_b, _} = step(c, id, %{do: "undo"}, was)
    wrong("typed, to undo", a, page_a) ++ wrong("undo", b, page_b)
  end

  defp open_and_publish(c, view) do
    id = create(c, "untouched-#{view}", EveryField.publishable())
    was = stored(c, id)
    open(c, view, id)
    publish(c, id, "#{view}: opened and published, no change", was)
  end

  # Publish, one edit in the published document, publish again.
  defp edit_and_publish(c, view) do
    id = create(c, "published-#{view}", EveryField.publishable())
    open(c, view, id)
    first = publish(c, id, "#{view}: published")
    {:ok, doc} = Content.get_document(id, c.type, @dataset)
    was = Map.put(doc.content, "title", doc.title)
    want = was |> Map.merge(EveryField.rewritten()) |> Map.put("probe", "probeXX")
    {lines, page, _} = step(c, id, %{do: "type", name: "doc[probe]", text: "XX"}, want)
    edited = wrong("#{view}: an edit in a published document", lines, page)
    first ++ edited ++ publish(c, id, "#{view}: published again")
  end

  # The second field is typed in before the first is saved.
  defp two_at_once(c, view) do
    id = create(c, "two-#{view}")
    open(c, view, id)
    was = stored(c, id)

    want =
      was
      |> Map.merge(EveryField.rewritten())
      |> Map.update!("str", &(&1 <> "XX"))
      |> put_in(["rows", Access.at(1), "title"], "TwoXX")

    first = say(c.browser, %{do: "type", name: "doc[str]", text: "XX"})
    act = %{do: "type", name: "doc[rows][1].title", text: "XX"}
    {lines, page, _} = step(c, id, act, want)
    wrong("#{view}: two edits at once", lines, "#{first} #{page}")
  end

  # The page is loaded again just after a word is typed. The word may be saved
  # or not; the rest may not change. Then one more edit.
  defp reload_in_the_middle(c, view) do
    id = create(c, "reload-#{view}")
    open(c, view, id)
    was = stored(c, id)
    first = say(c.browser, %{do: "type", name: "doc[str]", text: "XX"})
    say(c.browser, %{do: "reload"})
    str = stored(c, id)["str"]

    want =
      was
      |> Map.merge(EveryField.rewritten())
      |> Map.merge(%{"str" => str, "probe" => "probeXX"})

    {lines, page, _} = step(c, id, %{do: "type", name: "doc[probe]", text: "XX"}, want)

    lines =
      if str in [was["str"], was["str"] <> "XX"], do: lines, else: ["str: #{str}" | lines]

    wrong("#{view}: loaded again in the middle", lines, "#{first} #{page}")
  end

  defp publish(c, id, what, was \\ nil) do
    was = was || stored(c, id)
    said = say(c.browser, %{do: "publish"})

    published? = fn ->
      match?({:ok, _}, Content.get_document(id, c.type, @dataset)) and
        match?({:error, _}, Content.get_document("drafts." <> id, c.type, @dataset))
    end

    if wait(published?, 60) do
      IO.puts("-- published/api #{inspect(EveryField.differences(was, api(c, id, "published")))}")
      {:ok, doc} = Content.get_document(id, c.type, @dataset)

      wrong(what, EveryField.differences(was, Map.put(doc.content, "title", doc.title)), said)
    else
      wrong(what, ["not published"], "#{said} #{say(c.browser, %{do: "words"})}")
    end
  end

  # One act, then the store read until it holds `want`, for a while. What it
  # holds in the end, and how that differs.
  defp step(c, id, act, want) do
    said = say(c.browser, act)
    now = settled(c, id, want, if(said =~ "failed", do: 10, else: 35))

    case EveryField.differences(want, now) do
      [] -> {[], said, now}
      lines -> {lines, "#{said} #{say(c.browser, %{do: "words"})}", now}
    end
  end

  # Read every 100 ms: `want`, or what the store holds once it has stood still
  # for two seconds (an autosave waits half a second).
  defp settled(c, id, want, left, last \\ nil, still \\ 0) do
    now = stored(c, id)
    still = if now === last, do: still + 1, else: 0

    cond do
      now === want or left == 0 -> now
      still >= 20 -> now
      true -> Process.sleep(100) && settled(c, id, want, left - 1, now, still)
    end
  end

  # ── the page and the store ────────────────────────────────────────────────

  defp create(c, name, content \\ EveryField.content()) do
    id = "#{c.type}-#{name}"

    attrs = %{
      "doc_id" => "drafts." <> id,
      "title" => EveryField.title(),
      "content" => content
    }

    {:ok, _} = Content.upsert_document(c.type, attrs, @dataset, source: :api)
    # FIRST RUN: what the API changed at creation, and what it leaves out.
    sent = Map.put(content, "title", EveryField.title())
    IO.puts("\n-- sent/stored #{inspect(EveryField.differences(sent, stored(c, id)))}")

    IO.puts(
      "-- stored/api #{inspect(EveryField.differences(stored(c, id), api(c, id, "drafts")))}"
    )

    id
  end

  defp open(c, view, id) do
    path = if view == :desk, do: "_desk/#{c.type};#{id}", else: "#{c.type}/#{id}"
    said = say(c.browser, %{do: "open", path: scoped_studio("/d/#{@dataset}/studio/#{path}")})
    assert said =~ "done", said
  end

  defp stored(c, id) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, id, @dataset)
    Map.put(doc.content, "title", doc.title)
  end

  # The document as `GET /v1/data/doc` gives it, without the row's own marks.
  defp api(c, id, perspective) do
    id = if perspective == "drafts", do: "drafts." <> id, else: id

    body =
      scoped_conn()
      |> put_req_header("authorization", "Bearer " <> c.token)
      |> get("/v1/data/doc/#{@dataset}/#{c.type}/#{id}?perspective=#{perspective}")
      |> json_response(200)

    doc = body["result"] || body["document"] || body
    Map.reject(doc, fn {key, _} -> String.starts_with?(key, "_") or key == "status" end)
  end

  defp wait(_done?, 0), do: false
  defp wait(done?, n), do: done?.() or (Process.sleep(100) && wait(done?, n - 1))

  defp cookies(raw) do
    signed_in = post(scoped_conn(), "/login", %{"token" => raw})
    assert redirected_to(signed_in, 302)
    fetch_cookies(recycle_scoped(signed_in)).req_cookies
  end

  defp send_line(browser, line), do: assert(Port.command(browser, Jason.encode!(line) <> "\n"))

  defp say(browser, line) do
    send_line(browser, line)
    heard(browser, "")
  end

  defp heard(browser, output) do
    receive do
      {^browser, {:data, data}} ->
        output = output <> data
        if String.ends_with?(output, "\n"), do: String.trim(output), else: heard(browser, output)

      {^browser, {:exit_status, status}} ->
        flunk("The browser script ended (#{status}): #{output}")
    after
      45_000 -> flunk("The browser script went quiet: #{output}")
    end
  end
end
