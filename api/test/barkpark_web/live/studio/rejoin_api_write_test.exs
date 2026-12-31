defmodule BarkparkWeb.Studio.RejoinApiWriteTest do
  @moduledoc """
  task-5be42ee99b57d5d1 (#29411 review). A's socket drops while the server
  stays up; B saves the same row rich text (through the HTTP API, or a
  Studio page) while A is away. A's first post after the rejoin is typed on
  a socket gone, so its base is not known, and it is held over B's
  (`RichTextRemote.unknown/4`). The hold kept A's text whole and named no
  clash: the banner showed none of B's words, and A's next key on the view
  wrote over them with no word.

  A rejoin hold now carries theirs in the banner, as a clash hold does
  (lead ruling 2026-11-29). A post typed before the page drew the hold is
  held again; a post on the view that showed B's words is A's choice, as a
  clash's is (`ObjectRichTextHoldTest`). A post that draws as B's text
  holds nothing.

  Each post is the old page's own: its drawn inputs, its owner entries,
  the number bp-rt-remote.js reports and the digest it last drew. After the
  hold, the page reports the hold's number and the view's digest, as the
  browser does (rig, 2026-11-29).
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText
  alias Barkpark.Content
  alias BarkparkWeb.EditorPost
  alias BarkparkWeb.Studio.StudioLive.RejoinForm

  @moduletag :studio_live

  setup %{conn: conn} = ctx do
    c = setup_doc(conn)

    row = %{
      "type" => "composite",
      "name" => "row",
      "title" => "Row",
      "fields" => [
        %{"name" => "rt", "title" => "rt", "type" => "richText"},
        %{"name" => "note", "title" => "Note", "type" => "string"}
      ]
    }

    fields = [
      %{"name" => "title", "title" => "Title", "type" => "string"},
      # `of` as a list of members, or as the one member (`SchemaDefinition`).
      %{
        "name" => "rows",
        "title" => "Rows",
        "type" => "arrayOf",
        "of" => if(ctx[:shape] == :map, do: row, else: [row])
      }
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => c.type, "title" => "Rows", "visibility" => "public", "fields" => fields},
        "production"
      )

    c
  end

  defp row(key, text, note),
    do: %{"_type" => "row", "_key" => key, "rt" => [block("b#{key}", text)], "note" => note}

  defp store(c, rows) do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => %{"rows" => rows}},
        "production"
      )
  end

  # B's write through the HTTP API, as rev-c's rig sends it: createOrReplace
  # of the draft, with the session's token.
  defp api_store(c, rows) do
    raw = c.conn.private[:plug_session]["api_token"]

    body = %{
      "mutations" => [
        %{
          "createOrReplace" => %{
            "_type" => c.type,
            "_id" => "drafts." <> c.id,
            "title" => "T0",
            "rows" => rows
          }
        }
      ]
    }

    conn =
      scoped_conn()
      |> put_req_header("authorization", "Bearer " <> raw)
      |> put_req_header("content-type", "application/json")
      |> post("/w/default/p/default/v1/data/mutate/production", Jason.encode!(body))

    assert conn.status == 200, conn.resp_body
  end

  defp doc_path(c, :desk), do: "#{c.root}/_desk/#{c.type};#{c.id}"
  defp doc_path(c, :studio), do: "#{c.root}/#{c.type}/#{c.id}"
  defp list_path(c, :desk), do: "#{c.root}/_desk/#{c.type}"
  defp list_path(c, :studio), do: "#{c.root}/#{c.type}"

  defp tab(c, surface) do
    {:ok, view, _html} = live(c.conn, doc_path(c, surface), on_error: :warn)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  defp first_rt(c), do: words(hd(stored(c)["rows"])["rt"])

  # The editor form's inputs as the page draws them, by name.
  defp drawn(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(~s(#editor-form input[name^="doc["], #editor-form textarea[name^="doc["]))
    |> Enum.map(fn node ->
      [name] = LazyHTML.attribute(node, "name")

      value =
        case LazyHTML.tag(node) do
          ["textarea"] -> LazyHTML.text(node)
          _ -> List.first(LazyHTML.attribute(node, "value")) || ""
        end

      {name, value}
    end)
    |> Map.new()
  end

  defp owners(view) do
    ~r/name="_bp_rt_owner\[\]" value="([^"]*)"/
    |> Regex.scan(render(view))
    |> Enum.map(fn [_, v] -> String.replace(v, "&quot;", "\"") end)
  end

  defp mount_seq(a) do
    assert_push_event(a, "bp:rt-remote", %{values: %{"doc[rows][0].rt" => v}}, 3_000)
    v.seq
  end

  # The page's join params as `BarkparkFormConnectParams` sends them.
  defp join_params(a) do
    form = a |> render() |> LazyHTML.from_fragment() |> LazyHTML.query("#editor-form")
    [doc] = LazyHTML.attribute(form, "phx-value-_bp_doc")
    [gen] = LazyHTML.attribute(form, "data-bp-form-gen")
    %{"_mounts" => 1, "_bp_form" => %{"doc" => doc, "gen" => gen}}
  end

  # A new socket as a rejoin's first patch reads it (`RejoinFormGenTest`).
  defp rejoined(c, surface, params) do
    {:ok, view, _} = live(c.conn, list_path(c, surface), on_error: :warn)

    flags =
      %{editor_rejoined?: true, editor_rejoin_form: RejoinForm.from_params(params)}
      |> Map.merge(if surface == :desk, do: %{desk_rejoin?: true}, else: %{})

    :sys.replace_state(view.pid, fn state ->
      update_in(state.socket.assigns, &Map.merge(&1, flags))
    end)

    render_patch(view, doc_path(c, surface))
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  # The old page's post through the new socket: its drawn inputs with A's
  # rich text, its owner entries, the number it reports and, unless nil,
  # the digest its editor last drew.
  defp a_posts(view, inputs, owners, {seq, drew}, html, how) do
    params =
      inputs
      |> Map.put("doc[rows][0].rt", html)
      |> URI.encode_query()
      |> Plug.Conn.Query.decode()
      |> Map.merge(%{
        "_target" => ["doc[rows][0].rt"],
        "_bp_rt_owner" => owners,
        "_bp_rt_seen" => ["doc[rows][0].rt|#{seq}"]
      })
      |> then(&if drew, do: Map.put(&1, "_bp_rt_drew", ["doc[rows][0].rt|#{drew}"]), else: &1)

    EditorPost.hook(view, how, params)
  end

  # `a_posts/6` returns when the post is handled, its write with it: a save
  # is never left to a timer or a task. What the page sent itself meanwhile
  # (its own save's broadcast) is in its mailbox by then, and is handled
  # before the first call answers; what that sent, before the second.
  defp settled(view) do
    :sys.get_state(view.pid)
    :sys.get_state(view.pid)
  end

  defp b_saves(b, html) do
    params =
      drawn(b)
      |> Map.put("doc[rows][0].rt", html)
      |> URI.encode_query()
      |> Plug.Conn.Query.decode()
      |> Map.merge(%{"_target" => ["doc[rows][0].rt"], "_bp_rt_owner" => owners(b)})

    EditorPost.hook(b, "autosave", params)
  end

  # The digest row 0's owner entry names: the value the server drew it on.
  defp owner_drew(view) do
    Enum.find_value(owners(view), fn o ->
      case Jason.decode!(o) do
        ["doc[rows][0].rt", _key, digest | _] -> digest
        _ -> nil
      end
    end)
  end

  defp held?(view) do
    assigns = :sys.get_state(view.pid).socket.assigns
    Map.has_key?(assigns[:editor_rt_held] || %{}, "doc[rows][0].rt") or assigns[:doc_conflict]
  end

  # A's page at mount: its inputs, owner entries and {number, drawn digest}.
  defp a_page(c, surface) do
    store(c, [row("r1", "one", "n1"), row("r2", "two", "n2")])
    a = tab(c, surface)
    seq = mount_seq(a)
    {a, drawn(a), owners(a), {seq, owner_drew(a)}}
  end

  # The value the page is sent for row 0's rich text on a hold.
  defp held_push(view) do
    assert_push_event(
      view,
      "bp:rt-remote",
      %{values: %{"doc[rows][0].rt" => %{held: true} = v}},
      3_000
    )

    v
  end

  # B's write while A is away: to the store, through the API, or from a
  # Studio page.
  defp b_writes(c, a, surface, who, text) do
    rows = [row("r1", text, "n1"), row("r2", "two", "n2")]

    case who do
      :api ->
        GenServer.stop(a.pid, :normal)
        api_store(c, rows)

      :studio ->
        b = tab(c, surface)
        GenServer.stop(a.pid, :normal)
        b_saves(b, "<p>#{text}</p>")
        assert eventually(fn -> first_rt(c) == [text] end)
    end
  end

  # The texts the conflict banner shows as theirs.
  defp theirs(view) do
    ~r|class="bp-doc-conflict-theirs" data-version="theirs">([^<]*)<|
    |> Regex.scan(render(view))
    |> Enum.map(&List.last/1)
  end

  for shape <- [:list, :map],
      surface <- [:desk, :studio],
      how <- ["autosave", "save"],
      who <- [:api, :studio] do
    @surface surface
    @how how
    @who who

    @tag shape: shape
    test "#{shape}-of #{surface} #{how} #{who}: B writes the row rich text while A is away; the hold shows B's words",
         c do
      {a, inputs, owners, at} = a_page(c, @surface)
      join = join_params(a)
      b_writes(c, a, @surface, @who, "B1")

      a2 = rejoined(c, @surface, join)
      a_posts(a2, inputs, owners, at, "<p>one A</p>", @how)
      assert eventually(fn -> held?(a2) end), "not held: stored #{inspect(first_rt(c))}"
      h = held_push(a2)

      # Before: the banner named none of B's words.
      assert theirs(a2) == ["B1"], "banner without B's words: #{inspect(theirs(a2))}"
      assert first_rt(c) == ["B1"]

      # Typed before the page drew the hold: held again, B's words stay.
      a_posts(a2, inputs, owners, at, "<p>one A X</p>", @how)
      settled(a2)
      assert first_rt(c) == ["B1"]
      assert held?(a2)
      assert theirs(a2) == ["B1"]

      # On the view that showed B's words: A's choice, as a clash's.
      h2 = held_push(a2)
      v = Map.get(h2, :seq, h.seq)
      a_posts(a2, inputs, owners, {v, Map.get(h2, :digest)}, "<p>one A X Z</p>", @how)
      assert eventually(fn -> first_rt(c) == ["one A X Z"] end), "stored #{inspect(first_rt(c))}"
    end
  end

  for shape <- [:list, :map], surface <- [:desk, :studio], who <- [:api, :studio] do
    @surface surface
    @who who

    @tag shape: shape
    test "#{shape}-of #{surface} #{who}: B wrote what A typed while away: saved, no hold", c do
      {a, inputs, owners, at} = a_page(c, @surface)
      join = join_params(a)
      b_writes(c, a, @surface, @who, "one A")

      a2 = rejoined(c, @surface, join)
      a_posts(a2, inputs, owners, at, "<p>one A</p>", "autosave")
      settled(a2)
      assert first_rt(c) == ["one A"]
      refute held?(a2)
      assert theirs(a2) == []
    end
  end
end
