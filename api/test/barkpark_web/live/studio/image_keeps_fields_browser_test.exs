defmodule BarkparkWeb.Studio.ImageKeepsFieldsBrowserTest do
  @moduledoc """
  task-4a756d15b1672d5a, in Chrome: an editor changes one thing on an image,
  and nothing else stored on it is lost. In the desk and in the classic view;
  in a field, an object, a row, a list and a block of a text; in both shapes
  images are stored in (`{url, assetId}` and `{asset: {_ref}}`). The whole
  stored document is compared after each edit.

  When another image is chosen, what describes the old picture goes (`@picture`)
  and everything else stays: the caption, the credit, the alt text, the type,
  a key no one declared. Remove takes the image and all that is on it; in a
  list it leaves the row, empty, with its `_key` (task-55c5fa3274ae1182). What
  is written before an image is chosen is stored, and stays on the page.

  A failure lists every edit that lost or changed something, and what.
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.SanityImageFixtures, only: [upload!: 3, png: 2]

  alias Barkpark.{Auth, Content, Tenancy}

  @dataset "production"

  @picture ~w(asset url assetId width height lqip focalX focalY hotspot crop)

  unless System.get_env("BP_STUDIO_BROWSER_TEST") == "1" do
    @moduletag skip: "Set BP_STUDIO_BROWSER_TEST=1 and install Playwright to run the browser test"
  end

  @moduletag timeout: 240_000, ownership_timeout: 240_000

  setup do
    # What a server has unless it is told otherwise.
    before = Application.get_env(:barkpark, :canonical_shape_writes)
    Application.put_env(:barkpark, :canonical_shape_writes, false)
    on_exit(fn -> Application.put_env(:barkpark, :canonical_shape_writes, before) end)

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: proj.id]
    n = System.unique_integer([:positive])
    old = upload!(scope, png(640, 400), "old-#{n}.png")
    new = upload!(scope, png(300, 200), "new-#{n}.png")

    names = %{type: "kept_#{n}", card: "kept_card_#{n}"}

    for schema <- schemas(names) do
      {:ok, _} = Content.upsert_schema(Map.put(schema, "visibility", "public"), @dataset)
    end

    raw = "image-keeps-fields-" <> Ecto.UUID.generate()

    {:ok, _} =
      Auth.create_token(raw, "kept", @dataset, ~w(read write), Tenancy.get_default_workspace().id)

    server = start_supervised!({Bandit, plug: @endpoint, ip: {127, 0, 0, 1}, port: 0})
    assert {:ok, {_, port}} = ThousandIsland.listener_info(server)

    browser =
      Port.open({:spawn_executable, System.find_executable("node")}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: [Path.expand("../../../support/image_keeps_fields_browser.mjs", __DIR__)]
      ])

    send_line(browser, %{origin: "http://localhost:#{port}", cookies: cookies(raw)})
    # What the editor uploads: a picture the library does not have.
    bytes = png(330, 220)
    sha1 = :sha |> :crypto.hash(bytes) |> Base.encode16(case: :lower)

    {:ok,
     Map.merge(names, %{
       browser: browser,
       n: n,
       scope: scope,
       old: old,
       new: %{id: new.id, sha1: new.sha1, width: 300, height: 200},
       own: %{bytes: bytes, sha1: sha1, width: 330, height: 220}
     })}
  end

  for view <- [:desk, :classic] do
    @tag :studio_browser
    test "an image keeps what else is stored on it, #{view}", c do
      try_edits(c, unquote(view), fields(c), image_edits(c, unquote(view)))
    end

    @tag :studio_browser
    test "an image in a block of a text, #{view}", c do
      try_edits(c, unquote(view), text(c), block_edits(c))
    end
  end

  # The desk draws an image's own fields from what is stored, and the picker
  # keeps them itself: the two must say the same, also after another edit.
  @tag :studio_browser
  test "a caption written before the image, where images are stored as references", c do
    Application.put_env(:barkpark, :canonical_shape_writes, true)
    {name, path} = {"doc[pic_ref]", ["pic_ref"]}
    shows = &%{do: "shows", name: name, part: "caption", text: &1}

    write = %{do: "text", name: name, part: "caption", text: "Before the image"}
    stored = %{"_type" => "image", "caption" => "Before the image"}
    written = edit("the caption", write, fn was, _now -> Map.put(was, "pic_ref", stored) end)
    seen = &%{&1 | acts: &1.acts ++ [shows.("Before the image")]}
    gone = %{remove(name, path) | acts: [%{do: "remove", name: name}, shows.("")]}

    try_edits(c, :desk, c |> fields() |> Map.delete("pic_ref"), [
      seen.(written),
      seen.(probe()),
      seen.(choose(c, name, path)),
      gone,
      choose(c, name, path, "again")
    ])
  end

  # ── what the editor does, and what the store should hold after ────────────

  defp image_edits(c, view) do
    own =
      for field <- ~w(pic pic_ref) do
        name = "doc[#{field}]"

        [
          alt(name, [field]),
          if(view == :desk, do: caption(name, [field])),
          if(view == :desk, do: crop(name, [field]), else: focal(name, [field])),
          choose(c, name, [field]),
          remove(name, [field]),
          choose(c, name, [field], "again")
        ]
      end

    nested =
      for {name, path} <- [
            {"doc[box].pic", ["box", "pic"]},
            {"doc[box].pic_ref", ["box", "pic_ref"]},
            {"doc[rows][1].pic", ["rows", 1, "pic"]}
          ],
          do: [alt(name, path), focal(name, path), another(c, view, name, path)]

    # The desk draws a list of images without its pickers.
    list =
      for {name, path} <- [{"doc[pics][0]", ["pics", 0]}, {"doc[pics][1]", ["pics", 1]}],
          view == :classic,
          do: [
            alt(name, path),
            focal(name, path),
            choose(c, name, path),
            emptied(name, path),
            choose(c, name, path, "again")
          ]

    # The desk's row dialog can go away under the editor, and then nothing on
    # the page can be pressed (task-cfb82fb7d9cc774a): the row comes last.
    rows = Enum.take(nested, -1)
    nested = Enum.drop(nested, -1)

    List.flatten([own, nested, list, probe(), rows]) |> Enum.reject(&is_nil/1)
  end

  defp block_edits(c) do
    name = "doc[__object].pic"
    at = ["text", 1]

    [
      in_block(alt(name, at ++ ["pic"])),
      in_block(choose(c, name, at ++ ["pic"]))
    ]
  end

  defp in_block(%{acts: acts} = edit),
    do: %{edit | acts: [%{do: "openBlock", key: "k2"}] ++ acts ++ [%{do: "saveBlock"}]}

  defp edit(what, acts, want), do: %{what: what, acts: List.wrap(acts), want: want}

  # An edit of something else after them all: what was kept is still kept.
  defp probe do
    edit("another field", %{do: "type", name: "doc[probe]", text: "typed"}, fn was, _now ->
      Map.put(was, "probe", "typed")
    end)
  end

  defp alt(name, path) do
    act = %{do: "text", name: name, part: "alt", text: "Another alt"}
    edit("#{name}: alt text", act, &put(&1, path ++ ["alt"], &2, "Another alt"))
  end

  defp caption(name, path) do
    act = %{do: "text", name: name, part: "caption", text: "Another caption"}
    edit("#{name}: caption", act, &put(&1, path ++ ["caption"], &2, "Another caption"))
  end

  # The hotspot one step to the left, the crop one to the right.
  defp crop(name, path) do
    edit("#{name}: hotspot and crop", %{do: "crop", name: name}, fn was, _now ->
      update_in(was, access(path), fn image ->
        image =
          image
          |> put_in(["hotspot", "x"], 0.495)
          |> put_in(["crop", "left"], 0.105)
          |> put_in(["crop", "right"], 0.095)

        # `{url, assetId}` also carries the centre on its own.
        if image["url"], do: Map.put(image, "focalX", 0.495), else: image
      end)
    end)
  end

  # A click a quarter in and three quarters down.
  defp focal(name, path) do
    act = %{do: "focal", name: name, x: 0.25, y: 0.75}

    edit("#{name}: focal point", act, fn was, now ->
      hotspot = get_in(now, access(path ++ ["hotspot"])) || %{}
      {x, y} = {hotspot["x"], hotspot["y"]}
      hit? = is_number(x) and is_number(y) and abs(x - 0.25) < 0.02 and abs(y - 0.75) < 0.02
      {x, y} = if hit?, do: {x, y}, else: {0.25, 0.75}

      update_in(was, access(path), fn image ->
        image = Map.update!(image, "hotspot", &Map.merge(&1, %{"x" => x, "y" => y}))
        if image["url"], do: Map.merge(image, %{"focalX" => x, "focalY" => y}), else: image
      end)
    end)
  end

  # In the desk a row's fields are in a dialog, and the library opens under it
  # where nothing can be pressed. There the picture is uploaded.
  defp another(c, :desk, name, ["rows" | _] = path), do: upload(c, name, path)
  defp another(c, _view, name, path), do: choose(c, name, path)

  defp choose(c, name, path, again \\ nil) do
    act = %{do: "choose", name: name, id: c.new.id}
    edit("#{name}: another image #{again}", act, &chosen(c, c.new, path, &1, &2))
  end

  defp upload(c, name, path) do
    bytes = Base.encode64(c.own.bytes)
    act = %{do: "upload", name: name, file: "own-#{c.n}.png", bytes: bytes}
    edit("#{name}: an uploaded image", act, &chosen(c, c.own, path, &1, &2))
  end

  # Another picture: its own keys are the new one's, the rest is as it was.
  # An image with no alt text takes the picture's name from the library.
  defp chosen(c, new, path, was, now) do
    before = get_in(was, access(path)) || %{}
    after_ = get_in(now, access(path)) || %{}
    kept = Map.drop(before, @picture)
    seeded = if Map.has_key?(before, "alt"), do: %{}, else: Map.take(after_, ["alt"])

    picture =
      if List.last(path) == "pic_ref" or before["asset"],
        do: %{"_type" => "image", "asset" => asset(new)},
        else: picture(c, after_, before, new, hd(path) == "text")

    put_in(was, access(path), picture |> Map.merge(seeded) |> Map.merge(kept))
  end

  # What is stored about the new picture. A value the old one had too is not
  # about the new one. The save fills in the size, but not in a text's block.
  defp picture(c, image, before, new, in_text?) do
    size = %{"width" => new.width, "height" => new.height}

    if stored_sha1(c, image["assetId"]) == new.sha1 do
      about =
        image
        |> Map.take(~w(url assetId width height lqip))
        |> Map.reject(fn {key, value} -> before[key] == value end)

      if in_text?, do: about, else: Map.merge(about, size)
    else
      Map.merge(size, %{"assetId" => "the new picture's", "url" => "its address"})
    end
  end

  defp stored_sha1(c, id) when is_binary(id) do
    case Barkpark.Media.get_file(id, c.scope) do
      {:ok, file} -> file.sha1
      _ -> nil
    end
  end

  defp stored_sha1(_c, _id), do: nil

  defp asset(%{sha1: sha1, width: w, height: h}),
    do: %{"_type" => "reference", "_ref" => "image-#{sha1}-#{w}x#{h}-png"}

  defp remove(name, path) do
    edit("#{name}: removed", %{do: "remove", name: name}, fn was, _now ->
      Map.delete(was, hd(path))
    end)
  end

  # The row stays, with what tells it from the others.
  defp emptied(name, path) do
    edit("#{name}: removed", %{do: "remove", name: name}, fn was, _now ->
      update_in(was, access(path), &Map.take(&1, ["_key", "_type"]))
    end)
  end

  defp put(was, path, _now, value), do: put_in(was, access(path), value)

  defp access(path) do
    Enum.map(path, fn
      index when is_integer(index) -> Access.at(index)
      key -> key
    end)
  end

  # ── the document ──────────────────────────────────────────────────────────

  defp schemas(names) do
    field = fn name, decl -> Map.merge(decl, %{"name" => name, "title" => name}) end
    string = %{"type" => "string"}

    image = %{
      "type" => "image",
      "options" => %{"hotspot" => true},
      "fields" => [field.("alt", string), field.("caption", string)]
    }

    [
      %{
        "name" => names.card,
        "kind" => "object",
        "title" => "Card",
        "fields" => [field.("pic", image)]
      },
      %{
        "name" => names.type,
        "title" => "Kept",
        "fields" => [
          field.("title", string),
          field.("probe", string),
          field.("pic", image),
          field.("pic_ref", image),
          field.("box", %{
            "type" => "composite",
            "fields" => [
              field.("pic", image),
              field.("pic_ref", image)
            ]
          }),
          field.("rows", %{
            "type" => "arrayOf",
            "ordered" => true,
            "of" => %{
              "type" => "composite",
              "fields" => [
                field.("name", string),
                field.("pic", image)
              ]
            }
          }),
          # A list offers the alt text where the image itself says `alt`.
          field.("pics", %{"type" => "arrayOf", "of" => Map.put(image, "alt", true)}),
          field.("text", %{
            "type" => "richText",
            "blocks" => %{"of" => [%{"name" => names.card}]}
          })
        ]
      }
    ]
  end

  defp fields(c) do
    row = fn key ->
      %{
        "_key" => key,
        "_type" => "row",
        "name" => "Row #{key}",
        "pic" => pic(c),
        "unknown" => %{"deep" => ["x"]}
      }
    end

    %{
      "probe" => "probe",
      "pic" => pic(c),
      "pic_ref" => pic_ref(c),
      "box" => %{
        "pic" => pic(c),
        "pic_ref" => pic_ref(c),
        "unknown" => "kept"
      },
      "rows" => [row.("a"), row.("b")],
      "pics" => [keyed(pic(c), "i1"), keyed(pic_ref(c), "i2")]
    }
  end

  # A document of its own: a post of the other fields carries the text too.
  defp text(c) do
    %{
      "probe" => "probe",
      "text" => [
        %{
          "_type" => "block",
          "_key" => "k1",
          "style" => "normal",
          "markDefs" => [],
          "children" => [%{"_type" => "span", "_key" => "s1", "text" => "Words", "marks" => []}]
        },
        %{"_type" => c.card, "_key" => "k2", "pic" => pic(c), "more" => "kept"}
      ]
    }
  end

  defp keyed(value, key), do: Map.put(value, "_key", key)

  # The shape Studio's own picker writes, with fields of the image's own.
  defp pic(c) do
    c
    |> pic_ref()
    |> Map.delete("asset")
    |> Map.merge(%{
      "url" => "/media/files/#{c.old.path}",
      "assetId" => c.old.id,
      "width" => 640,
      "height" => 400,
      "lqip" => "data:image/png;base64,b2xk",
      "focalX" => 0.5,
      "focalY" => 0.5
    })
  end

  # Sanity's.
  defp pic_ref(c) do
    %{
      "_type" => "image",
      "asset" => asset(%{sha1: c.old.sha1, width: 640, height: 400}),
      "alt" => "An alt",
      "caption" => "A caption",
      "credit" => "A credit",
      "rights" => %{"until" => "2030-01-01", "by" => ["A", "B"]},
      "hotspot" => %{
        "_type" => "sanity.imageHotspot",
        "x" => 0.5,
        "y" => 0.5,
        "width" => 0.5,
        "height" => 0.25
      },
      "crop" => %{
        "_type" => "sanity.imageCrop",
        "top" => 0.125,
        "bottom" => 0.125,
        "left" => 0.1,
        "right" => 0.1
      }
    }
  end

  # ── the page and the store ────────────────────────────────────────────────

  defp try_edits(c, view, content, edits) do
    id = "kept-#{c.n}"
    attrs = %{"doc_id" => "drafts." <> id, "title" => "Kept", "content" => content}
    {:ok, _} = Content.upsert_document(c.type, attrs, @dataset, source: :api)
    was = stored(c, id)
    assert differences(content, Map.delete(was, "title")) == [], "the store changed the fixture"

    path = if view == :desk, do: "_desk/#{c.type};#{id}", else: "#{c.type}/#{id}"
    said = say(c.browser, %{do: "open", path: scoped_studio("/d/#{@dataset}/studio/#{path}")})
    assert said =~ "done", said

    {wrong, _} =
      Enum.reduce(edits, {[], was}, fn edit, {wrong, was} ->
        {lines, now} = step(c, id, edit, was)
        if lines != [], do: IO.puts("\n== #{view}: #{edit.what}\n  " <> Enum.join(lines, "\n  "))
        {if(lines == [], do: wrong, else: wrong ++ [edit.what]), now}
      end)

    send_line(c.browser, %{do: "close"})
    assert wrong == []
  end

  defp step(c, id, edit, was) do
    said = Enum.map(edit.acts, &say(c.browser, &1))
    failed = Enum.filter(said, &(not String.starts_with?(&1, "done") or &1 =~ "page error"))
    # An edit before this one can have lost the place of this one.
    want = fn now ->
      try do
        edit.want.(was, now)
      rescue
        e -> %{"no place for the edit" => Exception.message(e)}
      end
    end

    now = settled(c, id, want, if(failed == [], do: 60, else: 10))

    case differences(want.(now), now) do
      [] ->
        {failed, now}

      lines ->
        act = Enum.find(edit.acts, %{}, & &1[:name])
        {lines ++ failed ++ [say(c.browser, %{do: "words", name: act[:name]})], now}
    end
  end

  # Read every 100 ms: what is wanted, or what the store holds once it has
  # stood still for two and a half seconds (an autosave waits half a second).
  defp settled(c, id, want, left, last \\ nil, still \\ 0) do
    now = stored(c, id)
    still = if now === last, do: still + 1, else: 0

    if now === want.(now) or left == 0 or still >= 25 do
      now
    else
      Process.sleep(100)
      settled(c, id, want, left - 1, now, still)
    end
  end

  defp stored(c, id) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, id, @dataset)
    Map.put(doc.content, "title", doc.title)
  end

  # What differs between what is wanted and what is stored, one line a place.
  defp differences(want, now), do: want |> diff(now, "") |> List.flatten()

  defp diff(same, now, _at) when same === now, do: []

  defp diff(%{} = want, %{} = now, at) do
    for key <- (Map.keys(want) ++ Map.keys(now)) |> Enum.uniq() |> Enum.sort() do
      case {Map.fetch(want, key), Map.fetch(now, key)} do
        {{:ok, a}, {:ok, b}} -> diff(a, b, "#{at}.#{key}")
        {{:ok, a}, :error} -> ["#{at}.#{key}: #{short(a)} is gone"]
        {:error, {:ok, b}} -> ["#{at}.#{key}: #{short(b)} is new"]
      end
    end
  end

  defp diff(want, now, at) when is_list(want) and is_list(now) and length(want) == length(now) do
    [want, now]
    |> Enum.zip()
    |> Enum.with_index(fn {a, b}, i -> diff(a, b, "#{at}[#{i}]") end)
  end

  defp diff(want, now, at), do: ["#{at}: #{short(want)} became #{short(now)}"]

  defp short(value), do: value |> Jason.encode!() |> String.slice(0, 200)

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
