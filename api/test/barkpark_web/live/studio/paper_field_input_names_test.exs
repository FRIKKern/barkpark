defmodule BarkparkWeb.Studio.PaperFieldInputNamesTest do
  @moduledoc """
  The names a paper's field forms are posted under. LiveView's client adds an
  empty `_unused_` name beside each input nobody has typed in: names LiveView adds
  are not fields, and a field is stored as its own name was posted.

  A form is posted here as LiveView's client posts it, decoded as the socket
  decodes it. `__paper_field_names.test.mjs` runs that client on the same forms:
  both hold `fixtures/paper-field-forms.json`, this one against the forms the
  server draws and against its own posts.
  """
  use BarkparkWeb.ConnCase, async: false
  use BarkparkWeb.PaperEditorTestHelpers

  @paper "2026-12-26-paper-field-input-names"
  @fixture Path.expand(
             "../../../../assets/paper-editor-host-tests/fixtures/paper-field-forms.json",
             __DIR__
           )

  @people "c-people"
  @price "c-price"
  @blurb "c-blurb"
  @code "c-code"
  # Their field's own name holds `_unused_`.
  @flags "c-flags"
  @flag "c-flag"
  @drawn ~w(c-people c-tasks c-teams c-titles c-price c-words c-blurb)

  # `note` is stored in the row and not drawn, so no page ever posts it.
  @people_value [
    %{"_key" => "k1", "name" => "Ada", "role" => "Author", "note" => "note 1"},
    %{"_key" => "k2", "name" => "Grace", "role" => "Editor", "note" => "note 2"},
    %{"_key" => "k3", "name" => "Alan", "role" => "Reader", "note" => "note 3"}
  ]

  defp blocks do
    [
      list(@people, object("person", [text("name"), text("role")]), @people_value),
      list("c-tasks", object("task", [text("name"), field("done", "boolean")]), [
        %{"name" => "Write", "done" => "true"},
        %{"name" => "Print", "done" => "false"}
      ]),
      list(
        "c-teams",
        object("team", [
          text("title"),
          Map.put(field("tags", "arrayOf"), "of", text("tag")),
          Map.put(field("links", "arrayOf"), "of", object("link", [text("url")]))
        ]),
        [
          %{
            "_key" => "t1",
            "title" => "Desk",
            "tags" => ["news", "sport"],
            "links" => [%{"_key" => "l1", "url" => "/desk"}]
          }
        ]
      ),
      list("c-titles", Map.put(field("title", "localizedText"), "languages", ["nb", "en"]), [
        %{"_key" => "h1", "nb" => "Hei", "en" => "Hi"}
      ]),
      %{
        "id" => @price,
        "type" => "composite",
        "label" => "Price",
        "fields" => [text("amount"), text("currency"), field("vat", "boolean")],
        "value" => %{"amount" => "299", "currency" => "NOK", "vat" => "true"}
      },
      "c-words" |> list(text("word"), ["one", "two"]) |> Map.put("variant", "chips"),
      %{
        "id" => @blurb,
        "type" => "localizedText",
        "label" => "Blurb",
        "languages" => ["nb", "en"],
        "format" => "plain",
        "value" => %{"nb" => "Omtale", "en" => "Blurb"}
      },
      %{
        "id" => @code,
        "type" => "codelist",
        "label" => "Audience",
        "codelistId" => "onixedit:audience",
        "version" => 73,
        "value" => "01"
      },
      list(@flags, object("flag", [text("is_unused_flag")]), [
        %{"_key" => "f1", "is_unused_flag" => "row"}
      ]),
      %{
        "id" => @flag,
        "type" => "composite",
        "label" => "Flag",
        "fields" => [text("is_unused_flag")],
        "value" => %{"is_unused_flag" => "object"}
      }
    ]
  end

  defp list(id, of, value) do
    %{
      "id" => id,
      "type" => "arrayOf",
      "label" => id,
      "ordered" => true,
      "of" => of,
      "value" => value
    }
  end

  defp object(name, fields), do: Map.put(field(name, "composite"), "fields", fields)
  defp text(name), do: field(name, "string")
  defp field(name, type), do: %{"name" => name, "title" => name, "type" => type}

  setup %{conn: conn} do
    {:ok, _} =
      Content.upsert_paper(
        Barkpark.LabelFixtures.paper_attrs(%{slug: @paper, dataset: @dataset, blocks: blocks()})
      )

    {:ok, page: open(conn)}
  end

  defp open(conn) do
    {:ok, view, _html} = live(conn, scoped_studio("/d/#{@dataset}/studio/paper/#{@paper}"))
    open_editor(view)
    view
  end

  describe "the shared fixture" do
    test "holds the forms the server draws", %{page: page} do
      forms = fixture()
      assert Enum.sort(Map.keys(forms)) == Enum.sort(@drawn)

      for {block, %{"controls" => controls}} <- forms do
        assert {block, controls(page, block)} == {block, controls}

        form = form_element(page, block)
        assert attr(form, "id")
        assert attr(form, "phx-change") == "inner-change"
        assert attr(form, "phx-target")
        assert attr(form, "phx-auto-recover") == nil
      end
    end

    test "holds the posts this file makes of them" do
      for {block, %{"controls" => controls, "posts" => posts}} <- fixture(),
          %{"typed" => words, "heard" => heard, "sent" => sent} <- posts do
        assert recovered?(controls) == (sent != nil), block

        if sent do
          posted = controls |> type(words) |> serialize(if(heard, do: Map.keys(words), else: []))
          assert {block, posted} == {block, Enum.map(sent, &List.to_tuple/1)}
        end
      end
    end
  end

  describe "a form posted whole" do
    for block <- @drawn do
      test "#{block}: nobody has typed in it, and the value stays", %{page: page} do
        post!(page, unquote(block), page |> controls(unquote(block)) |> serialize([]))
        assert stored(unquote(block)) == drawn(unquote(block))
      end
    end

    test "a code is stored as its own name was posted", %{page: page} do
      post!(page, @code, [{"_unused_value", ""}, {"value", "02"}])
      assert stored(@code) == "02"
    end

    test "a field somebody emptied is stored empty, and the others stay", %{page: page} do
      form = page |> controls(@people) |> type(%{"[1].role" => ""})
      post!(page, @people, serialize(form, ["[1].role"]))
      assert stored(@people) == put_in(@people_value, [Access.at(1), "role"], "")
    end

    test "a language somebody emptied is stored empty, and the other stays", %{page: page} do
      form = page |> controls(@blurb) |> type(%{"nb" => ""})
      post!(page, @blurb, serialize(form, ["nb"]))
      assert stored(@blurb) == %{"nb" => "", "en" => "Blurb"}
    end
  end

  describe "a field whose own name holds _unused_" do
    test "is stored in a row", %{page: page} do
      form = page |> controls(@flags) |> type(%{"[0].is_unused_flag" => "typed"})
      post!(page, @flags, serialize(form, []))
      assert stored(@flags) == [%{"_key" => "f1", "is_unused_flag" => "typed"}]
    end

    test "is stored in an object", %{page: page} do
      [%{"name" => name}] = form = controls(page, @flag)
      post!(page, @flag, form |> type(%{name => "typed"}) |> serialize([]))
      assert stored(@flag) == %{"is_unused_flag" => "typed"}
    end
  end

  describe "a form saved by its block" do
    test "a field somebody emptied is stored empty", %{page: page} do
      save!(page, typed(page, @people, %{"[0].name" => ""}))
      assert stored(@people) == put_in(@people_value, [Access.at(0), "name"], "")
    end

    test "names LiveView adds are not fields there either", %{page: page} do
      form = page |> controls(@people) |> type(%{"[0].name" => "Ada Lovelace"})
      values = form |> serialize(["[0].name"]) |> Map.new()
      save!(page, %{block: @people, values: values})
      assert stored(@people) == put_in(@people_value, [Access.at(0), "name"], "Ada Lovelace")
    end
  end

  describe "a new connection" do
    test "forms nobody has touched leave each block as it is", %{conn: conn, page: page} do
      page = reconnect(conn, page, @drawn)
      reconnect(conn, page, @drawn)

      for block <- @drawn, do: assert({block, stored(block)} == {block, drawn(block)})
    end

    for {action, index, words, expected} <- [
          {"remove_row", 0, %{"[0].name" => "Grace Hopper"}, ["Grace Hopper", "Alan"]},
          {"add_row", nil, %{"[3].name" => "Edsger"}, ["Ada", "Grace", "Alan", "Edsger"]},
          {"move_down", 0, %{"[1].name" => "Ada Lovelace"}, ["Grace", "Ada Lovelace", "Alan"]}
        ] do
      test "after #{action}, a form typed before it", %{conn: conn, page: page} do
        press!(page, unquote(action), unquote(index))
        pressed = stored(@people)
        form = typed(page, @people, unquote(Macro.escape(words)))

        page = reconnect(conn, page, [@people])
        # A new row's inputs are empty, and are posted so.
        assert stored(@people) == Enum.map(pressed, &Map.merge(%{"name" => "", "role" => ""}, &1))

        save!(page, form)
        assert Enum.map(stored(@people), & &1["name"]) == unquote(expected)
      end
    end

    # The block's own hook stops the event LiveView marks an input by, so both.
    for {heard, what} <- [{["[0].role"], "heard"}, {[], "did not hear"}] do
      test "a field emptied before it, which LiveView #{what}", %{conn: conn, page: page} do
        reconnect(conn, page, [@people, @price], %{"[0].role" => ""}, unquote(heard))

        assert stored(@people) == put_in(@people_value, [Access.at(0), "role"], "")
        assert stored(@price) == drawn(@price)
      end
    end
  end

  # ── what a page sends ─────────────────────────────────────────────────────

  defp form_element(view, block) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(~s([data-block-id="#{block}"] form))
  end

  # The form's named inputs in the page's order, as the fixture writes them.
  # `own_change`: the input has a `phx-change` of its own.
  defp controls(view, block) do
    for input <- view |> form_element(block) |> LazyHTML.query("[name]"),
        [tag] = LazyHTML.tag(input),
        tag in ~w(input textarea select) do
      {type, value} =
        if tag == "input",
          do: {attr(input, "type") || "text", attr(input, "value") || ""},
          else: {tag, LazyHTML.text(input)}

      %{"type" => type, "name" => attr(input, "name"), "value" => value}
      |> flag("own_change", attr(input, "phx-change"))
      |> flag("checked", attr(input, "checked"))
    end
  end

  defp flag(control, _name, nil), do: control
  defp flag(control, name, _value), do: Map.put(control, name, true)

  defp attr(element, name), do: element |> LazyHTML.attribute(name) |> List.first()

  defp type(controls, words) do
    for {name, _word} <- words,
        do: assert(Enum.any?(controls, &(&1["name"] == name)), "no input #{name}")

    Enum.map(controls, &Map.put(&1, "value", Map.get(words, &1["name"], &1["value"])))
  end

  # LiveView's `serializeForm` (phoenix_live_view 1.1.36): an empty `_unused_`
  # name before each value of a name, when LiveView has heard typing in no input of
  # that name and they are not all hidden. An unticked box has no value.
  defp serialize(controls, heard) do
    unused =
      for {name, same} <- Enum.group_by(controls, & &1["name"]),
          name not in heard,
          Enum.any?(same, &(&1["type"] != "hidden")),
          do: name

    Enum.flat_map(controls, fn %{"name" => name, "value" => value} = control ->
      cond do
        control["type"] == "checkbox" and !control["checked"] -> []
        name in unused -> [{unused(name), ""}, {name, value}]
        true -> [{name, value}]
      end
    end)
  end

  # LiveView's `prependFormDataKey(key, "_unused_")`.
  defp unused(name), do: Regex.replace(~r/([^\[\]]+)(\]?(\[\])?)$/, name, "_unused_\\1\\2")

  # LiveView's `pushFormRecovery`: only a form with a named input that has no
  # `phx-change` of its own is sent when the page joins again.
  defp recovered?(controls), do: Enum.any?(controls, &(not is_map_key(&1, "own_change")))

  # The browser keeps its forms, with the words typed in them, and LiveView posts
  # them to the new page. Words are typed in the blocks that have such an input.
  defp reconnect(conn, old, blocks, words \\ %{}, heard \\ []) do
    forms =
      for block <- blocks do
        controls = controls(old, block)
        names = Enum.map(controls, & &1["name"])
        {block, type(controls, Map.take(words, names))}
      end

    view = open(conn)

    for {block, controls} <- forms,
        recovered?(controls),
        do: post!(view, block, serialize(controls, heard))

    view
  end

  defp post!(view, block, pairs) do
    values = pairs |> URI.encode_query() |> Plug.Conn.Query.decode()
    {name, _value} = List.last(pairs)

    view
    |> form_of(block)
    |> render_hook("inner-change", Map.put(values, "_target", [name]))

    assert %{saved: true} = result(view)
  end

  defp form_of(view, block), do: element(view, ~s([data-block-id="#{block}"] form))

  # The form as its block saves it: its values, without LiveView's names.
  defp typed(view, block, words) do
    values = view |> controls(block) |> type(words) |> Map.new(&{&1["name"], &1["value"]})
    %{block: block, values: values}
  end

  defp save!(view, form) do
    view
    |> form_of(form.block)
    |> render_hook("inner-flush", %{
      "request_id" => Ecto.UUID.generate(),
      "if_rev" => assigns(view).paper_rev,
      "values" => form.values
    })

    assert %{saved: true} = result(view)
  end

  defp press!(view, action, index) do
    at = if index, do: ~s([phx-value-index="#{index}"]), else: ""

    view
    |> element(~s([data-block-id="#{@people}"] button[phx-value-action="#{action}"]#{at}))
    |> render_click(%{
      "action" => action,
      "op_id" => Ecto.UUID.generate(),
      "request_id" => Ecto.UUID.generate(),
      "if_rev" => assigns(view).paper_rev
    })

    assert %{saved: true} = result(view)
  end

  # ── what is stored ────────────────────────────────────────────────────────

  defp fixture, do: @fixture |> File.read!() |> Jason.decode!()

  defp drawn(block), do: blocks() |> Enum.find(&(&1["id"] == block)) |> Map.fetch!("value")

  defp stored(block) do
    Content.paper_blocks(@paper, @dataset) |> Enum.find(&(&1["id"] == block)) |> Map.get("value")
  end

  defp result(view), do: assigns(view)[:last_paper_save_result]

  # The save runs in a message the block sends the page: `render/1` waits for it.
  defp assigns(view) do
    render(view)
    :sys.get_state(view.pid).socket.assigns
  end
end
