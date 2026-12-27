defmodule BarkparkWeb.Studio.ListImageLibraryBrowserTest do
  @moduledoc """
  In Chrome: an editor chooses a picture from the library in a row of a list, and
  writes its alt text. The library opens over the row's own dialog, by mouse and
  by keys, on a phone, in light and in dark. The picture is stored in the row it
  was chosen for, also when another editor has moved the row meanwhile. The focus
  goes back to the button the library was opened with. A word marked in a text is
  linked to a file chosen in the same library.
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.SanityImageFixtures, only: [upload!: 3, png: 2]

  alias Barkpark.{Auth, Content, Tenancy}

  @dataset "production"

  unless System.get_env("BP_STUDIO_BROWSER_TEST") == "1" do
    @moduletag skip: "Set BP_STUDIO_BROWSER_TEST=1 and install Playwright to run the browser test"
  end

  @moduletag timeout: 180_000, ownership_timeout: 180_000

  # A list says that its images have an alt text in one of these ways.
  @declared [
    flag: %{"alt" => true},
    option: %{"options" => %{"alt" => true}},
    field: %{"fields" => [%{"name" => "alt", "title" => "Alt", "type" => "string"}]}
  ]

  setup do
    # What a server has unless it is told otherwise.
    before = Application.get_env(:barkpark, :canonical_shape_writes)
    Application.put_env(:barkpark, :canonical_shape_writes, false)
    on_exit(fn -> Application.put_env(:barkpark, :canonical_shape_writes, before) end)

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: proj.id]
    n = System.unique_integer([:positive])
    one = upload!(scope, png(300, 200), "one-#{n}.png")
    two = upload!(scope, png(320, 210), "two-#{n}.png")
    type = "list_image_#{n}"

    lists =
      for {name, declared} <- @declared do
        image = Map.put(declared, "type", "image")
        %{"name" => "#{name}", "type" => "arrayOf", "of" => image}
      end

    rows = %{
      "name" => "rows",
      "title" => "Rows",
      "type" => "arrayOf",
      "ordered" => true,
      "of" => %{
        "type" => "composite",
        "fields" => [
          %{"name" => "name", "title" => "Name", "type" => "string"},
          %{"name" => "pic", "title" => "Picture", "type" => "image"}
        ]
      }
    }

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "List image",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "type" => "string"}, rows | lists]
        },
        @dataset
      )

    raw = "list-image-" <> Ecto.UUID.generate()
    workspace_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "list image", @dataset, ~w(read write), workspace_id)
    signed_in = post(scoped_conn(), "/login", %{"token" => raw})
    assert redirected_to(signed_in, 302)

    server = start_supervised!({Bandit, plug: @endpoint, ip: {127, 0, 0, 1}, port: 0})
    assert {:ok, {_, port}} = ThousandIsland.listener_info(server)

    browser =
      Port.open({:spawn_executable, System.find_executable("node")}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: [Path.expand("../../../support/list_image_library_browser.mjs", __DIR__)]
      ])

    cookies = fetch_cookies(recycle_scoped(signed_in)).req_cookies
    send_line(browser, %{origin: "http://localhost:#{port}", cookies: cookies})

    {:ok, browser: browser, type: type, one: one.id, two: two.id}
  end

  @tag :studio_browser
  test "two rows each get their own picture, one by mouse and one by keys", c do
    id = create(c, two_rows())
    open(c, :desk, id)

    for {key, picture, by} <- [{"a", c.one, "mouse"}, {"b", c.two, "keys"}] do
      opened = say(c, %{do: "library", key: key, by: by})
      assert %{"on_top" => true, "in_view" => true, "focus" => "bp-ab-search"} = opened

      chosen = say(c, %{do: "choose", id: picture, by: by})
      back = "bp-mp-browse in #{key}"
      assert %{"open" => false, "row_dialog" => true, "focus" => ^back} = chosen

      # The save draws the row's picker again: the focus is still on its button.
      assert wait(fn -> picture_in(c, id, key) == picture end), inspect(stored(c, id))
      assert %{"row_dialog" => true, "focus" => ^back} = say(c, %{do: "wait", ms: 1_000})
      say(c, %{do: "closeRow"})
    end

    assert picture_in(c, id, "a") == c.one
    assert picture_in(c, id, "b") == c.two
    done(c)
  end

  @tag :studio_browser
  test "Escape closes the library alone, and the focus is on its button", c do
    id = create(c, two_rows())
    open(c, :desk, id)
    assert %{"on_top" => true} = say(c, %{do: "library", key: "a", by: "keys"})

    assert %{"open" => false, "row_dialog" => true, "focus" => "bp-mp-browse in a"} =
             say(c, %{do: "key", key: "Escape"})

    assert %{"row_dialog" => false} = say(c, %{do: "key", key: "Escape"})
    assert picture_in(c, id, "a") == nil
    done(c)
  end

  # The rows hold nothing yet, so nothing but their keys tells them apart.
  for view <- [:desk, :classic] do
    @tag :studio_browser
    test "a row moved while the library is open gets its own picture, #{view}", c do
      id = create(c, two_rows())
      open(c, unquote(view), id)
      open(c, unquote(view), id, page: 1)

      assert %{"on_top" => true} = say(c, %{do: "library", key: "b", by: "mouse"})
      say(c, %{do: "moveDown", page: 1, path: "doc[rows]", first: "b"})
      say(c, %{do: "choose", id: c.one, by: "mouse"})

      wait(fn -> picture_in(c, id, "b") == c.one end)
      now = stored(c, id)["rows"]
      assert Enum.map(now, & &1["_key"]) == ["b", "a"]
      assert picture_in(c, id, "b") == c.one, inspect(now)
      assert picture_in(c, id, "a") == nil, inspect(now)
      done(c)
    end
  end

  @tag :studio_browser
  test "on a phone, in light and in dark, the library is whole and on top", c do
    id = create(c, two_rows())

    colours =
      for scheme <- ["light", "dark"] do
        open(c, :desk, id, width: 390, scheme: scheme)
        opened = say(c, %{do: "library", key: "a", by: "mouse"})
        assert %{"on_top" => true, "in_view" => true, "background" => colour} = opened
        say(c, %{do: "key", key: "Escape"})
        colour
      end

    assert [light, dark] = colours
    assert light != dark
    done(c)
  end

  @tag :studio_browser
  test "each image of a classic list has an alt text, and it can be written with a pause", c do
    pictures = fn ->
      for {id, key} <- [{c.one, "a"}, {c.two, "b"}],
          do: %{"_key" => key, "_type" => "image", "assetId" => id, "url" => "/media/#{id}.png"}
    end

    id = create(c, Map.new(@declared, fn {name, _} -> {"#{name}", pictures.()} end))
    open(c, :classic, id)

    for {name, _} <- @declared do
      said = say(c, %{do: "alt", name: "doc[#{name}][1]", text: ["A boat", " at sea"]})
      assert said["box"] == "A boat at sea"
      saved? = fn -> alts(c, id, name) == [nil, "A boat at sea"] end
      assert wait(saved?), "#{name}: #{inspect(alts(c, id, name))}"
    end

    done(c)
  end

  # The library is a modal dialog: until it is shut the text under it takes no link.
  @tag :studio_browser
  test "a marked word is linked to a file of the library, and is still marked", c do
    c = with_text(c)

    words = %{
      "_type" => "block",
      "_key" => "k1",
      "style" => "normal",
      "markDefs" => [],
      "children" => [
        %{"_type" => "span", "_key" => "s1", "text" => "A boat at sea", "marks" => []}
      ]
    }

    id = create(c, %{"body" => [words]})
    open(c, :classic, id)

    links =
      for {word, file, by} <- [{"boat", c.one, "mouse"}, {"sea", c.two, "keys"}] do
        said = say(c, %{do: "linkFile", name: "doc[body]", word: word, id: file, by: by})
        assert %{"modal" => true, "open" => false, "url" => url} = said
        assert %{"link" => ^url, "marked" => ^word, "focus" => "bp-rte-body"} = said
        {word, url}
      end

    assert wait(fn -> file_links(c, id) == links end), inspect(stored(c, id))
    done(c)
  end

  @tag :studio_browser
  test "an image field and an image in a list each get the picture chosen for them", c do
    c = with_text(c)
    old = %{"_type" => "image", "assetId" => c.two, "url" => "/media/#{c.two}.png"}
    id = create(c, %{"pics" => for(key <- ["a", "b"], do: Map.put(old, "_key", key))})
    open(c, :classic, id)

    chosen = fn ->
      now = stored(c, id)
      cover = now["cover"]
      {is_map(cover) && cover["assetId"], Enum.map(now["pics"], & &1["assetId"])}
    end

    for {name, want} <- [
          {"doc[cover]", {c.one, [c.two, c.two]}},
          {"doc[pics][1]", {c.one, [c.two, c.one]}}
        ] do
      assert %{"on_top" => true} = say(c, %{do: "libraryFor", name: name})
      assert %{"open" => false} = say(c, %{do: "choose", id: c.one, by: "mouse"})
      assert wait(fn -> chosen.() == want end), "#{name}: #{inspect(stored(c, id))}"
    end

    done(c)
  end

  # ── the page and the store ────────────────────────────────────────────────

  # A type with a text that takes file links, an image and a list of images.
  defp with_text(c) do
    type = c.type <> "_text"
    to = %{"name" => "internalLink", "type" => "reference", "to" => [%{"type" => type}]}
    link = %{"name" => "link", "kind" => "object", "fields" => [to]}

    fields = [
      %{"name" => "title", "type" => "string"},
      %{"name" => "body", "title" => "Body", "type" => "richText"},
      %{"name" => "cover", "title" => "Cover", "type" => "image"},
      %{"name" => "pics", "type" => "arrayOf", "of" => %{"type" => "image"}}
    ]

    for schema <- [link, %{"name" => type, "fields" => fields}] do
      schema = Map.merge(%{"title" => "Text", "visibility" => "public"}, schema)
      {:ok, _} = Content.upsert_schema(schema, @dataset)
    end

    %{c | type: type}
  end

  # Each linked word of the first paragraph, with the address of its file.
  defp file_links(c, id) do
    [%{"children" => spans, "markDefs" => defs} | _] = stored(c, id)["body"]

    for %{"marks" => [mark], "text" => text} <- spans do
      link = Enum.find(defs, %{}, &(&1["_key"] == mark))
      {text, link["damFileUrl"]}
    end
  end

  defp two_rows,
    do: %{"rows" => [%{"_key" => "a", "name" => "First"}, %{"_key" => "b", "name" => "Second"}]}

  defp create(c, content) do
    id = "#{c.type}-doc"
    attrs = %{"doc_id" => "drafts." <> id, "title" => "T", "content" => content}
    {:ok, _} = Content.upsert_document(c.type, attrs, @dataset, source: :api)
    id
  end

  defp open(c, view, id, more \\ []) do
    BarkparkWeb.QuietPages.wait()
    path = if view == :desk, do: "_desk/#{c.type};#{id}", else: "#{c.type}/#{id}"
    path = scoped_studio("/d/#{@dataset}/studio/#{path}")
    say(c, Map.merge(%{do: "open", path: path}, Map.new(more)))
  end

  defp stored(c, id) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, id, @dataset)
    doc.content
  end

  defp picture_in(c, id, key) do
    row = Enum.find(stored(c, id)["rows"], &(&1["_key"] == key))
    if is_map(row["pic"]), do: row["pic"]["assetId"]
  end

  defp alts(c, id, name), do: Enum.map(stored(c, id)["#{name}"], & &1["alt"])

  defp done(c) do
    BarkparkWeb.QuietPages.wait()
    send_line(c.browser, %{do: "close"})
  end

  defp wait(done?, n \\ 50)
  defp wait(_done?, 0), do: false
  defp wait(done?, n), do: done?.() or (Process.sleep(100) && wait(done?, n - 1))

  defp send_line(browser, line), do: assert(Port.command(browser, Jason.encode!(line) <> "\n"))

  # What the page shows after `line`. A thing the editor could not do fails here.
  defp say(c, line) do
    send_line(c.browser, line)
    said = c.browser |> heard("") |> Jason.decode!()
    refute said["failed"], "#{inspect(line)}: #{inspect(said)}"
    said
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
