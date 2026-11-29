defmodule BarkparkWeb.Studio.RowRichTextRejoinDrewTest do
  @moduledoc """
  task-016c8bbb86652a74: after a socket rejoin (every deploy), A's post of
  a row rich text typed while the socket was down carries the old socket's
  number, below this socket's born number, and was held under "Updated by
  another user", though no one else saved.

  The page now reports the digest of the value each editor last DREW
  (`_bp_rt_drew[]`, bp-rt-remote.js): a drawn push's, or the owner
  entry's before any. When it is the value this socket holds, the post is
  read as typed on it. A change pushed and drawn, then put back, or one
  still waiting undrawn, names another draw: held. A post without the
  field, or with one that is not one, is read as main reads it: held.

  Each post is the old page's own: its drawn inputs, its owner entries,
  the number bp-rt-remote.js reports and the digest it last drew.
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText
  alias Barkpark.Content
  alias BarkparkWeb.EditorPost
  alias BarkparkWeb.Studio.StudioLive.Handlers.RichTextRemote
  alias BarkparkWeb.Studio.StudioLive.Handlers.TextConfirmed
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

  defp row_push(view) do
    assert_push_event(view, "bp:rt-remote", %{values: %{"doc[rows][0].rt" => v}}, 3_000)
    v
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

  for shape <- [:list, :map], surface <- [:desk, :studio], how <- ["autosave", "save"] do
    @surface surface
    @how how

    @tag shape: shape
    test "#{shape}-of #{surface} #{how}: typed offline on the value the store holds: saved; a second post too",
         c do
      {a, inputs, owners, at} = a_page(c, @surface)

      a2 = rejoined(c, @surface, join_params(a))
      a_posts(a2, inputs, owners, at, "<p>one A</p>", @how)

      assert eventually(fn -> first_rt(c) == ["one A"] end), inspect(first_rt(c))
      refute held?(a2)

      # The page is sent its own post on this socket's number, and draws it.
      assert_push_event(
        a2,
        "bp:rt-remote",
        %{values: %{"doc[rows][0].rt" => %{own: true} = own}},
        3_000
      )

      assert own.digest == TextConfirmed.digest(own.html) and own.html =~ "one A"
      a_posts(a2, inputs, owners, {own.seq, own.digest}, "<p>one A Z</p>", @how)

      assert eventually(fn -> first_rt(c) == ["one A Z"] end), inspect(first_rt(c))
      refute held?(a2)
    end

    @tag shape: shape
    test "#{shape}-of #{surface} #{how}: B's change pushed and drawn, then put back by B; A typed on it: held",
         c do
      {a, inputs, owners, _at} = a_page(c, @surface)
      b = tab(c, @surface)
      b_saves(b, "<p>one X</p>")
      x = row_push(a)
      store(c, [row("r1", "one", "n1"), row("r2", "two", "n2")])

      a2 = rejoined(c, @surface, join_params(a))
      a_posts(a2, inputs, owners, {x.seq, TextConfirmed.digest(x.html)}, "<p>one X A</p>", @how)

      assert eventually(fn -> held?(a2) end)
      assert first_rt(c) == ["one"]
    end

    @tag shape: shape
    test "#{shape}-of #{surface} #{how}: B's change pushed, waiting undrawn (A typing); A's post: held",
         c do
      {a, inputs, owners, {_seq, drew}} = a_page(c, @surface)
      b = tab(c, @surface)
      b_saves(b, "<p>one X</p>")
      x = row_push(a)

      a2 = rejoined(c, @surface, join_params(a))
      a_posts(a2, inputs, owners, {x.seq - 1, drew}, "<p>one A</p>", @how)

      assert eventually(fn -> held?(a2) end)
      assert first_rt(c) == ["one X"]
    end

    @tag shape: shape
    test "#{shape}-of #{surface} #{how}: a post without the drawn digest, or with a bad one: held, as main",
         c do
      {a, inputs, owners, {seq, drew}} = a_page(c, @surface)
      a2 = rejoined(c, @surface, join_params(a))

      for bad <- [nil, String.upcase(drew), drew <> "0"] do
        a_posts(a2, inputs, owners, {seq, bad}, "<p>one A</p>", @how)
        assert eventually(fn -> held?(a2) end), inspect(bad)
        assert first_rt(c) == ["one"]
      end
    end
  end

  test "the drawn digests are read bounded" do
    d = "0123456789abcdef"
    assert RichTextRemote.drew(["doc[rows][0].rt|#{d}"]) == %{"doc[rows][0].rt" => d}
    assert RichTextRemote.drew(nil) == %{}
    assert RichTextRemote.drew("doc[rows][0].rt|#{d}") == %{}

    for bad <- ["rows[0].rt|#{d}", "doc[a]|#{d}0", "doc[a]|ABCDEF0123456789", "doc[a|b]|#{d}", 7] do
      assert RichTextRemote.drew(["doc[x]|#{d}", bad]) == %{}, inspect(bad)
    end

    entries = for i <- 0..500, do: "doc[rows][#{i}].rt|#{d}"
    assert RichTextRemote.drew(entries) == %{}
    assert map_size(RichTextRemote.drew(Enum.take(entries, 500))) == 500
  end
end
