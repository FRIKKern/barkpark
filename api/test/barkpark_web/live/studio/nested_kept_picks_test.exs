defmodule BarkparkWeb.Studio.NestedKeptPicksTest do
  @moduledoc """
  task-7d380466631c886a (#29302): a reference or image nested in an object
  or an array row is drawn once (`phx-update="ignore"`), as a top-level one
  is, and its hidden input keeps the value it was drawn with. B picked new
  ones while A's socket was down; A's rejoined page posts its whole form
  with the next key in another field, and the old values read as A's edits
  against the rejoin's fresh load (`ObjectRebase`): B's picks were written
  over, with no banner. `KeptPicks` (#29075) kept only the top-level ones.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText

  alias Barkpark.Content
  alias BarkparkWeb.Components.FieldInputs

  @moduletag :studio_live

  @old_img %{"asset" => %{"_ref" => "image-old", "_type" => "reference"}, "_type" => "image"}
  @new_img %{"asset" => %{"_ref" => "image-new", "_type" => "reference"}, "_type" => "image"}
  @a_img %{"asset" => %{"_ref" => "image-a", "_type" => "reference"}, "_type" => "image"}

  @card_ref "doc[card].author"
  @card_pic "doc[card].pic"
  @row_ref "doc[items][0].ref"
  @row_pic "doc[items][0].pic"
  @names [@card_ref, @card_pic, @row_ref, @row_pic]

  setup %{conn: conn} do
    c = setup_doc(conn)
    {:ok, schema} = Content.get_schema(c.type, "production")

    pick_fields = fn ref_name ->
      [
        %{"name" => ref_name, "title" => "Ref", "type" => "reference", "refType" => c.type},
        %{"name" => "pic", "title" => "Pic", "type" => "image"}
      ]
    end

    fields =
      schema.fields ++
        [
          %{
            "name" => "card",
            "title" => "Card",
            "type" => "composite",
            "fields" => pick_fields.("author")
          },
          %{
            "name" => "items",
            "title" => "Items",
            "type" => "arrayOf",
            "of" => [
              %{
                "type" => "composite",
                "name" => "item",
                "title" => "Item",
                "fields" => pick_fields.("ref")
              }
            ]
          }
        ]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => c.type,
          "title" => "Nested picks",
          "visibility" => "public",
          "fields" => fields
        },
        "production"
      )

    put_picks(c, c.id <> "-old", @old_img)
    c
  end

  defp ref(id), do: %{"_ref" => id, "_type" => "reference"}
  defp h(text), do: "<p>#{text}</p>"

  defp put_picks(c, ref_id, img) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, "production")

    content =
      doc.content
      |> Map.put("card", %{"author" => ref(ref_id), "pic" => img})
      |> Map.put("items", [
        %{"_type" => "item", "_key" => "i1", "ref" => ref(ref_id), "pic" => img}
      ])

    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => doc.title, "content" => content},
        "production"
      )
  end

  defp doc_path(c, :desk), do: "#{c.root}/_desk/#{c.type};#{c.id}"
  defp doc_path(c, :studio), do: "#{c.root}/#{c.type}/#{c.id}"
  defp list_path(c, :desk), do: "#{c.root}/_desk/#{c.type}"
  defp list_path(c, :studio), do: "#{c.root}/#{c.type}"

  defp tab(c, surface) do
    {:ok, view, _html} = live(c.conn, doc_path(c, surface))
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  # A socket that rejoined (as `RejoinStalePickTest`): the rejoin's flags
  # are set before the document's patch reads them.
  defp rejoined(c, surface) do
    {:ok, view, _} = live(c.conn, list_path(c, surface))
    flags = %{editor_rejoined?: true}
    flags = if surface == :desk, do: Map.put(flags, :desk_rejoin?, true), else: flags

    :sys.replace_state(view.pid, fn state ->
      update_in(state.socket.assigns, &Map.merge(&1, flags))
    end)

    render_patch(view, doc_path(c, surface))
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  defp unescape(v),
    do:
      v
      |> String.replace("&quot;", ~s("))
      |> String.replace("&#39;", "'")
      |> String.replace("&amp;", "&")

  # Every input the page's form posts besides the rich text: the hidden
  # inputs of the nested pickers, the rows' `_key`/`_type`, and the marks
  # each picker posts with them, as the page posts them.
  defp page_form(view) do
    html = render(view)

    inputs =
      for [tag] <- Regex.scan(~r/<input\b[^>]*>/, html),
          [_, name] <- [Regex.run(~r/\sname="([^"]*)"/, tag)],
          name = unescape(name),
          String.starts_with?(name, ["doc[card]", "doc[items]", "_bp_drawn"]),
          value = (Regex.run(~r/\svalue="([^"]*)"/, tag, capture: :all_but_first) || [""]) |> hd(),
          do: {name, unescape(value)}

    {lists, singles} = Enum.split_with(inputs, fn {name, _} -> String.ends_with?(name, "[]") end)

    lists
    |> Enum.group_by(&String.trim_trailing(elem(&1, 0), "[]"), &elem(&1, 1))
    |> Map.merge(Map.new(singles))
  end

  defp post(view, target, form, extra) do
    params =
      form
      |> Map.merge(extra)
      |> Map.put("_target", target)
      |> Map.update("doc", %{"title" => "T0"}, &Map.put(&1, "title", "T0"))

    view |> element("#editor-form") |> render_change(params)
  end

  defp body_key(view, text, form, extra \\ %{}),
    do: post(view, ["doc[body]"], form, Map.put(extra, "doc", %{"body" => h(text)}))

  defp save(view, form, extra) do
    params =
      form |> Map.merge(extra) |> Map.put("doc", %{"title" => "T0", "body" => h("body0 S")})

    view |> element("#editor-form") |> render_submit(params)
  end

  defp picks(c) do
    s = stored(c)
    [row | _] = s["items"]

    %{
      @card_ref => FieldInputs.reference_id(s["card"]["author"]),
      @card_pic => s["card"]["pic"]["asset"]["_ref"],
      @row_ref => FieldInputs.reference_id(row["ref"]),
      @row_pic => row["pic"]["asset"]["_ref"]
    }
  end

  defp all(ref_id, img_id),
    do: %{@card_ref => ref_id, @card_pic => img_id, @row_ref => ref_id, @row_pic => img_id}

  # A's page, drawn with the old picks; its socket drops, B picks new ones in
  # the object and the row, and A's page rejoins a new socket with its stale
  # widgets.
  defp away_while_b_picks(c, surface) do
    a = tab(c, surface)
    form = page_form(a)
    for name <- @names, do: assert(Map.has_key?(form, name), "#{name} not on the page")
    assert form[@card_ref] == c.id <> "-old"
    assert form[@row_pic] =~ "image-old"
    GenServer.stop(a.pid, :normal)
    put_picks(c, c.id <> "-new", @new_img)
    {rejoined(c, surface), form}
  end

  for surface <- [:desk, :studio] do
    @surface surface

    test "#{surface} rejoin: a key in the body keeps B's nested references and images", c do
      {a2, form} = away_while_b_picks(c, @surface)
      body_key(a2, "body0 A7", form)
      assert eventually(fn -> words(stored(c)["body"]) == ["body0 A7"] end)

      assert picks(c) == all(c.id <> "-new", "image-new"),
             "A's stale nested picks were written over B's"

      assert [%{"_key" => "i1"}] = stored(c)["items"]
    end

    test "#{surface} rejoin: a Save keeps B's nested references and images", c do
      {a2, form} = away_while_b_picks(c, @surface)
      save(a2, form, %{})
      assert eventually(fn -> words(stored(c)["body"]) == ["body0 S"] end)

      assert picks(c) == all(c.id <> "-new", "image-new"),
             "A's stale nested picks were written over B's on Save"
    end

    test "#{surface} rejoin control: A's own nested picks on the stale page, on a body key, are written",
         c do
      {a2, form} = away_while_b_picks(c, @surface)
      a_img = Jason.encode!(@a_img)

      mine = %{
        @card_ref => c.id <> "-a",
        @card_pic => a_img,
        @row_ref => c.id <> "-a",
        @row_pic => a_img
      }

      body_key(a2, "body0 A8", Map.merge(form, mine))
      assert eventually(fn -> words(stored(c)["body"]) == ["body0 A8"] end)
      assert picks(c) == all(c.id <> "-a", "image-a"), "A's own nested picks were dropped"
    end

    test "#{surface} control: a nested pick posted as its own change is written", c do
      a = tab(c, @surface)
      form = page_form(a)
      post(a, [@row_ref], Map.put(form, @row_ref, c.id <> "-x"), %{})
      assert eventually(fn -> picks(c)[@row_ref] == c.id <> "-x" end)

      form = page_form(a)
      post(a, [@card_pic], Map.put(form, @card_pic, Jason.encode!(@a_img)), %{})
      assert eventually(fn -> picks(c)[@card_pic] == "image-a" end)
    end

    # The widget is drawn again from the value A picked (its wrapper id is
    # keyed by value): a pick back to the first value is a pick on it.
    test "#{surface} control: a nested pick back to the first value, after the redraw, is written",
         c do
      a = tab(c, @surface)
      old = c.id <> "-old"
      post(a, [@card_ref], Map.put(page_form(a), @card_ref, c.id <> "-x"), %{})
      assert eventually(fn -> picks(c)[@card_ref] == c.id <> "-x" end)
      assert page_form(a)[@card_ref] == c.id <> "-x"

      post(a, [@card_ref], Map.put(page_form(a), @card_ref, old), %{})
      assert eventually(fn -> picks(c)[@card_ref] == old end), "A's pick back was dropped"
    end
  end
end
