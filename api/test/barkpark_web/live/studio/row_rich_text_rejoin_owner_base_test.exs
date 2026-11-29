defmodule BarkparkWeb.Studio.RowRichTextRejoinOwnerBaseTest do
  @moduledoc """
  task-016c8bbb86652a74: after a socket rejoin (a deploy, a network drop),
  A's post of a row rich text typed while the socket was down carries the
  old socket's seen number, below this socket's born number, so it was read
  as typed on a value not known (`RichTextRemote.split/4`) and held under
  "Updated by another user", though no one else saved.

  The post's owner entry carries the digest of the value its editor was
  drawn on. When that is the value the store holds now, the base is known:
  the post is saved as typed. A post drawn on a value the store no longer
  holds, or with no owner entry, is still held.

  Each post is the old page's own: its drawn inputs, its owner entries and
  the seen number the old socket gave it at mount.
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
  # rich text, its owner entries (unless `owners: false`) and the old seen number.
  defp a_posts(view, {inputs, owners}, seq, html, how) do
    params =
      inputs
      |> Map.put("doc[rows][0].rt", html)
      |> URI.encode_query()
      |> Plug.Conn.Query.decode()
      |> Map.merge(%{
        "_target" => ["doc[rows][0].rt"],
        "_bp_rt_seen" => ["doc[rows][0].rt|#{seq}"]
      })
      |> then(&if owners, do: Map.put(&1, "_bp_rt_owner", owners), else: &1)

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

  defp held?(view) do
    assigns = :sys.get_state(view.pid).socket.assigns
    Map.has_key?(assigns[:editor_rt_held] || %{}, "doc[rows][0].rt") or assigns[:doc_conflict]
  end

  for shape <- [:list, :map], surface <- [:desk, :studio], how <- ["autosave", "save"] do
    @surface surface
    @how how

    @tag shape: shape
    test "#{shape}-of #{surface} #{how}: typed while the socket was down on the value the store holds: saved, no banner",
         c do
      store(c, [row("r1", "one", "n1"), row("r2", "two", "n2")])
      a = tab(c, @surface)
      seq = mount_seq(a)
      page = {drawn(a), owners(a)}

      a2 = rejoined(c, @surface, join_params(a))
      a_posts(a2, page, seq, "<p>one A</p>", @how)

      assert eventually(fn -> first_rt(c) == ["one A"] end), inspect(first_rt(c))
      refute held?(a2)
    end

    @tag shape: shape
    test "#{shape}-of #{surface} #{how}: B saved while A's socket was down; A's post drawn on the old value: held",
         c do
      store(c, [row("r1", "one", "n1"), row("r2", "two", "n2")])
      a = tab(c, @surface)
      seq = mount_seq(a)
      page = {drawn(a), owners(a)}
      store(c, [row("r1", "one B", "n1"), row("r2", "two", "n2")])

      a2 = rejoined(c, @surface, join_params(a))
      a_posts(a2, page, seq, "<p>one A</p>", @how)

      assert eventually(fn -> held?(a2) end)
      assert first_rt(c) == ["one B"]
    end

    @tag shape: shape
    test "#{shape}-of #{surface} #{how}: A typed on B's change pushed before the drop; B put the drawn value back: held",
         c do
      store(c, [row("r1", "one", "n1"), row("r2", "two", "n2")])
      a = tab(c, @surface)
      _ = mount_seq(a)
      page = {drawn(a), owners(a)}
      b = tab(c, @surface)
      b_saves(b, "<p>one X</p>")

      assert_push_event(
        a,
        "bp:rt-remote",
        %{values: %{"doc[rows][0].rt" => %{seq: pushed}}},
        3_000
      )

      store(c, [row("r1", "one", "n1"), row("r2", "two", "n2")])

      a2 = rejoined(c, @surface, join_params(a))
      a_posts(a2, page, pushed, "<p>one X A</p>", @how)

      assert eventually(fn -> held?(a2) end)
      assert first_rt(c) == ["one"]
    end

    @tag shape: shape
    test "#{shape}-of #{surface} #{how}: a post with no owner entry, on the old number: held as before",
         c do
      store(c, [row("r1", "one", "n1"), row("r2", "two", "n2")])
      a = tab(c, @surface)
      seq = mount_seq(a)
      {inputs, _owners} = {drawn(a), owners(a)}

      a2 = rejoined(c, @surface, join_params(a))
      a_posts(a2, {inputs, false}, seq, "<p>one A</p>", @how)

      assert eventually(fn -> held?(a2) end)
      assert first_rt(c) == ["one"]
    end
  end
end
