defmodule BarkparkWeb.Studio.KeptCodelistValueTest do
  @moduledoc """
  task-244b9a6f67d38779: a flat codelist (the `<select>`, and the combobox of
  a long flat list) over a stored value that is not a code: a number, an
  object, a list.

  The control can only show a string, so it drew none, and posted "" for the
  field with every change of the form: an edit to any OTHER field deleted
  the stored value. That held in the old Studio and in the desk, which both
  draw a top-level codelist through `Plugins.Adapter` and `CodelistField`.

  The tests post the form as the browser does (`form/3` reads each control's
  posted value from the page), with an edit to `notes` only, and read the
  store.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Content.Codelists
  alias Barkpark.Tenancy

  @dataset "production"

  @values [number: 7, object: %{"code" => "A1"}, list: ["A1", "B2"]]

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    flat = "onixedit:kc-flat-#{n}"
    long = "onixedit:kc-long-#{n}"

    {:ok, _} =
      Codelists.register("onixedit", flat, %{
        issue: "1",
        name: "Flat",
        values: [
          %{code: "A1", translations: [%{language: "eng", label: "A one"}]},
          %{code: "B2", translations: [%{language: "eng", label: "B two"}]}
        ]
      })

    # A flat list over the 100-entry threshold: the editor draws a combobox.
    {:ok, _} =
      Codelists.register("onixedit", long, %{
        issue: "1",
        name: "Long",
        values:
          for(
            i <- 1..120,
            do: %{code: "L#{i}", translations: [%{language: "eng", label: "Long #{i}"}]}
          )
      })

    type = "kc_book_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Kept codes",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "type" => "string"},
            %{"name" => "flat", "title" => "Flat", "type" => "codelist", "codelistId" => flat},
            %{"name" => "long", "title" => "Long", "type" => "codelist", "codelistId" => long},
            %{"name" => "notes", "type" => "string"}
          ]
        },
        @dataset
      )

    docs =
      for {kind, value} <- @values, into: %{} do
        id = "kc-#{kind}-#{n}"

        {:ok, _} =
          Content.create_document(
            type,
            %{
              "doc_id" => id,
              "title" => "Book",
              "content" => %{"flat" => value, "long" => value}
            },
            @dataset
          )

        {kind, id}
      end

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "kept-code-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "kept-code", @dataset, ~w(read write admin), ws_id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})
    root = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio"

    {:ok, conn: conn, root: root, type: type, docs: docs}
  end

  defp address(c, :studio, kind), do: "#{c.root}/#{c.type}/#{c.docs[kind]}"
  defp address(c, :desk, kind), do: "#{c.root}/_desk/#{c.type};#{c.docs[kind]}"

  defp open(c, surface, kind) do
    {:ok, view, _} = live(c.conn, address(c, surface, kind))
    if surface == :desk, do: render_async(view, 5_000)
    assert has_element?(view, "#editor-form")
    view
  end

  defp stored(c, kind) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.docs[kind], @dataset)
    doc.content || %{}
  end

  defp change(view, doc, target) do
    view
    |> form("#editor-form", %{"doc" => doc})
    |> render_change(%{"_target" => ["doc", target]})
  end

  for surface <- [:studio, :desk], {kind, value} <- @values do
    test "#{surface}, a stored #{kind}: an edit to another field keeps it in the select and the combobox",
         c do
      view = open(c, unquote(surface), unquote(kind))
      change(view, %{"notes" => "typed"}, "notes")

      assert stored(c, unquote(kind))["notes"] == "typed"
      assert stored(c, unquote(kind))["flat"] == unquote(Macro.escape(value))
      assert stored(c, unquote(kind))["long"] == unquote(Macro.escape(value))
    end
  end

  test "studio: the Save button's post, which names no field, keeps a stored object", c do
    view = open(c, :studio, :object)

    view
    |> form("#editor-form", %{"doc" => %{"notes" => "saved"}})
    |> render_submit()

    assert stored(c, :object)["notes"] == "saved"
    assert stored(c, :object)["flat"] == %{"code" => "A1"}
    assert stored(c, :object)["long"] == %{"code" => "A1"}
  end

  for surface <- [:studio, :desk] do
    test "#{surface}: the select says what is stored is not a code, and a pick or a clear still writes",
         c do
      view = open(c, unquote(surface), :object)

      assert [option] =
               view
               |> render()
               |> LazyHTML.from_fragment()
               |> LazyHTML.query(~s(select[name="doc[flat]"] option[selected]))
               |> Enum.to_list()

      assert LazyHTML.attribute(option, "data-codelist-kept") == ["true"]
      assert LazyHTML.text(option) =~ "Not a code"

      change(view, %{"flat" => "B2"}, "flat")
      assert stored(c, :object)["flat"] == "B2"
      # The other one is still not touched.
      assert stored(c, :object)["long"] == %{"code" => "A1"}

      change(view, %{"long" => "L7"}, "long")
      assert stored(c, :object)["long"] == "L7"

      change(view, %{"flat" => ""}, "flat")
      refute Map.has_key?(stored(c, :object), "flat")
    end

    test "#{surface}: choosing — Select — over what is stored clears it", c do
      view = open(c, unquote(surface), :number)
      change(view, %{"flat" => ""}, "flat")

      refute Map.has_key?(stored(c, :number), "flat")
      assert stored(c, :number)["long"] == 7
    end
  end

  # task-06f9fe167ea290dc: the list has the code "7" (or, for 9, has not). The
  # field showed no pick, and in an object or a row none at all. 7 is an
  # integer in the store before and after: an edit elsewhere does not touch it.
  describe "a stored number a short list reads as a code" do
    setup c do
      n = System.unique_integer([:positive])
      list = "onixedit:kc-num-#{n}"
      type = "kc_num_#{n}"

      {:ok, _} =
        Codelists.register("onixedit", list, %{
          issue: "1",
          name: "Numbers",
          values:
            for(
              i <- 7..8,
              do: %{code: "#{i}", translations: [%{language: "eng", label: "No #{i}"}]}
            )
        })

      code = %{"name" => "code", "type" => "codelist", "codelistId" => list}

      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => type,
            "title" => "Numbers",
            "visibility" => "public",
            "fields" => [
              %{"name" => "title", "type" => "string"},
              Map.put(code, "name", "flat"),
              %{"name" => "box", "type" => "composite", "fields" => [code]},
              %{"name" => "codes", "type" => "arrayOf", "of" => code},
              %{
                "name" => "lists",
                "type" => "composite",
                "fields" => [%{"name" => "codes", "type" => "arrayOf", "of" => code}]
              },
              %{"name" => "notes", "type" => "string"}
            ]
          },
          @dataset
        )

      docs =
        for value <- [7, 9], into: %{} do
          id = "kc-num-#{value}-#{n}"

          {:ok, _} =
            Content.create_document(
              type,
              %{"doc_id" => id, "title" => "Book", "content" => numbers(value)},
              @dataset
            )

          {value, id}
        end

      {:ok, type: type, docs: Map.merge(c.docs, docs)}
    end

    defp numbers(value) do
      %{
        "flat" => value,
        "box" => %{"code" => value},
        "codes" => [value, "8"],
        "lists" => %{"codes" => [value, "8"]}
      }
    end

    defp picked(view, name) do
      for option <-
            view
            |> render()
            |> LazyHTML.from_fragment()
            |> LazyHTML.query(~s(#editor-form select[name="#{name}"] option[selected])),
          do: {LazyHTML.attribute(option, "value"), LazyHTML.text(option)}
    end

    @selects ["doc[flat]", "doc[box].code", "doc[codes][0]", "doc[lists].codes[0]"]

    for surface <- [:studio, :desk], {value, words} <- [{7, "No 7"}, {9, "9 (not in list)"}] do
      test "#{surface}, #{value}: every control shows it, and edits elsewhere and a Save keep the number",
           c do
        view = open(c, unquote(surface), unquote(value))
        code = to_string(unquote(value))

        for name <- @selects do
          assert [{[^code], text}] = picked(view, name)
          assert text =~ unquote(words), name
        end

        for words <- ["typed", "typed again"] do
          change(view, %{"notes" => words}, "notes")
          held = stored(c, unquote(value))
          assert held["notes"] == words
          assert Map.take(held, ~w(flat box codes lists)) == numbers(unquote(value))
        end

        if unquote(surface) == :studio do
          view |> form("#editor-form", %{"doc" => %{"notes" => "saved"}}) |> render_submit()
          held = stored(c, unquote(value))
          assert held["notes"] == "saved"
          assert Map.take(held, ~w(flat box codes lists)) == numbers(unquote(value))
        end

        # A pick in the field itself is still written.
        change(view, %{"flat" => "8"}, "flat")
        assert stored(c, unquote(value))["flat"] == "8"
        assert stored(c, unquote(value))["box"] == %{"code" => unquote(value)}
      end
    end
  end
end
