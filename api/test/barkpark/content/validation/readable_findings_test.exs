defmodule Barkpark.Content.Validation.ReadableFindingsTest do
  @moduledoc """
  Which findings of a refused publish its caller may see: exactly those at a
  field the caller's own read of the draft would show (task-e9084f271efa4439).
  """
  use ExUnit.Case, async: true

  alias Barkpark.Content.{CallerContext, Document}
  alias Barkpark.Content.Validation.ReadableFindings

  @owner "0b7c7f0e-1111-4111-8111-000000000001"

  defp person(id), do: %CallerContext{principal_type: :user, user_id: id}
  defp stranger, do: person("0b7c7f0e-2222-4222-8222-000000000002")
  defp admin, do: %{stranger() | is_admin: true}

  defp at(path, extra \\ %{}),
    do: Map.merge(%{path: path, message: "Required", code: :required, params: %{}}, extra)

  defp shown(fields, content, findings, caller) do
    draft = %Document{title: "T", content: content, owner_id: @owner}

    findings
    |> ReadableFindings.filter(draft, %{"fields" => fields}, caller)
    |> Enum.map(& &1.path)
  end

  test "a private field, set or missing, is dropped for everyone but an admin" do
    fields = [
      %{"name" => "title", "type" => "string", "private" => true},
      %{"name" => "open", "type" => "string"},
      %{"name" => "shut", "type" => "string", "private" => true}
    ]

    findings = [at("/title"), at("/open"), at("/shut")]

    for content <- [%{}, %{"open" => "a", "shut" => "b"}] do
      assert shown(fields, content, findings, stranger()) == ["/open"]
      assert shown(fields, content, findings, nil) == ["/open"]
      assert shown(fields, content, findings, admin()) == ["/title", "/open", "/shut"]
    end
  end

  test "an owner-only field is shown to the owner, a readable_by field to those it names" do
    fields = [
      %{"name" => "mine", "type" => "string", "visibility" => "owner_only"},
      %{"name" => "ours", "type" => "string", "readable_by" => [@owner]}
    ]

    findings = [at("/mine"), at("/ours")]
    assert shown(fields, %{}, findings, person(@owner)) == ["/mine", "/ours"]
    assert shown(fields, %{}, findings, stranger()) == []
  end

  test "an array item is judged by its own member type" do
    member = fn name, private? ->
      %{
        "name" => name,
        "type" => "composite",
        "fields" => [%{"name" => "note", "type" => "string", "private" => private?}]
      }
    end

    fields = [
      %{
        "name" => "rows",
        "type" => "arrayOf",
        "of" => [member.("open", false), member.("shut", true)]
      }
    ]

    content = %{"rows" => [%{"_type" => "open"}, %{"_type" => "shut", "note" => "x"}]}
    findings = [at("/rows/0/note"), at("/rows/1/note")]
    assert shown(fields, content, findings, stranger()) == ["/rows/0/note"]
  end

  test "a block's private field is dropped in both stored shapes of a rich text value" do
    callout = %{
      "name" => "callout",
      "fields" => [
        %{"name" => "text", "type" => "text"},
        %{"name" => "memo", "type" => "text", "private" => true}
      ]
    }

    fields = [
      %{
        "name" => "body",
        "type" => "richText",
        "editor" => "blocks",
        "blocks" => %{"of" => [callout]}
      }
    ]

    blocks = [%{"type" => "paragraph", "content" => []}, %{"type" => "callout"}]
    findings = [at("/body/1/text"), at("/body/1/memo")]

    for body <- [blocks, %{"blocks" => blocks}] do
      assert shown(fields, %{"body" => body}, findings, stranger()) == ["/body/1/text"]
    end
  end

  test "a private field of an image stored as its address is dropped" do
    fields = [
      %{
        "name" => "cover",
        "type" => "image",
        "fields" => [
          %{"name" => "alt", "type" => "string"},
          %{"name" => "rights", "type" => "string", "private" => true}
        ]
      }
    ]

    findings = [at("/cover/alt"), at("/cover/rights")]
    content = %{"cover" => "https://example.com/a.png"}
    assert shown(fields, content, findings, stranger()) == ["/cover/alt"]
  end

  test "a JSON schema finding is judged by the spot its params name" do
    fields = [
      %{
        "name" => "spec",
        "type" => "composite",
        "fields" => [
          %{"name" => "open", "type" => "string"},
          %{"name" => "shut", "type" => "string", "private" => true}
        ]
      }
    ]

    findings =
      for spot <- ["#/open", "#/shut"],
          do: at("/spec", %{code: :json_schema, params: %{path: spot}})

    draft = %Document{title: "T", content: %{"spec" => %{"shut" => 1}}, owner_id: @owner}

    assert [%{params: %{path: "#/open"}}] =
             ReadableFindings.filter(findings, draft, %{"fields" => fields}, stranger())
  end

  test "an encrypted field is dropped whether it is unset, plain or an array's item" do
    fields = [
      %{"name" => "open", "type" => "string"},
      %{"name" => "sealed", "type" => "string", "encrypted" => true, "readable_by" => [@owner]},
      %{
        "name" => "rows",
        "type" => "arrayOf",
        "of" => %{
          "type" => "composite",
          "fields" => [
            %{"name" => "side", "type" => "string"},
            %{"name" => "code", "type" => "string", "encrypted" => true}
          ]
        }
      },
      %{
        "name" => "codes",
        "type" => "arrayOf",
        "of" => %{"type" => "string", "encrypted" => true}
      }
    ]

    findings = Enum.map(~w(/open /sealed /rows/0/side /rows/0/code /codes/0), &at/1)

    for content <- [
          %{"rows" => [%{}], "codes" => [nil]},
          %{"sealed" => "a", "rows" => [%{"code" => "b"}], "codes" => ["c"]}
        ] do
      # `readable_by` does not open an encrypted field, as in a read.
      assert shown(fields, content, findings, person(@owner)) == ["/open", "/rows/0/side"]
      assert length(shown(fields, content, findings, admin())) == 5
    end
  end

  test "a cross-field finding is kept only when every field it names may be read" do
    fields = [
      %{"name" => "open", "type" => "string"},
      %{"name" => "also", "type" => "string"},
      %{"name" => "shut", "type" => "string", "private" => true},
      %{
        "name" => "rows",
        "type" => "arrayOf",
        "of" => %{
          "type" => "composite",
          "fields" => [
            %{"name" => "side", "type" => "string"},
            %{"name" => "note", "type" => "string", "private" => true}
          ]
        }
      }
    ]

    cross = fn path, names ->
      at(path, %{code: :cross_validation, params: %{fields: names, name: "r", level: "error"}})
    end

    content = %{"rows" => [%{}, %{}]}

    kept = [
      cross.("/open", ["open", "also"]),
      cross.("/_document", []),
      cross.("/rows/1/side", ["side"]),
      cross.("/open", ["open", "rows.side"]),
      cross.("/rows", ["side"])
    ]

    dropped = [
      cross.("/open", ["open", "shut"]),
      cross.("/rows/1/side", ["side", "note"]),
      cross.("/open", ["open", "rows.note"]),
      cross.("/rows", ["side", "note"])
    ]

    draft = %Document{title: "T", content: content, owner_id: @owner}
    schema = %{"fields" => fields}

    assert ReadableFindings.filter(kept ++ dropped, draft, schema, stranger()) == kept
    assert ReadableFindings.filter(kept ++ dropped, draft, schema, admin()) == kept ++ dropped
  end

  test "a cross-field finding's fields are judged by the schema, not by the rows stored" do
    for hidden <- [%{"private" => true}, %{"encrypted" => true}] do
      fields = [
        %{"name" => "open", "type" => "string"},
        %{
          "name" => "rows",
          "type" => "arrayOf",
          "of" => %{
            "type" => "composite",
            "fields" => [
              %{"name" => "side", "type" => "string"},
              Map.merge(%{"name" => "note", "type" => "string"}, hidden)
            ]
          }
        }
      ]

      cross = &at("/open", %{code: :cross_validation, params: %{fields: &1}})
      kept = cross.(["open", "rows.side"])

      for content <- [%{}, %{"rows" => nil}, %{"rows" => []}, %{"rows" => [%{}]}] do
        draft = %Document{title: "T", content: content, owner_id: @owner}
        findings = [cross.(["open", "rows.note"]), kept]
        shown = ReadableFindings.filter(findings, draft, %{"fields" => fields}, stranger())
        assert shown == [kept]
      end
    end
  end

  test "an encrypted item type hides its own items, not the others in the list" do
    member = &%{"name" => &1, "type" => "composite", "fields" => &2}

    fields = [
      %{
        "name" => "rows",
        "type" => "arrayOf",
        "of" => [
          member.("open", [%{"name" => "side", "type" => "string"}]),
          Map.put(member.("shut", [%{"name" => "code", "type" => "string"}]), "encrypted", true)
        ]
      }
    ]

    # The third item is sealed: it no longer says which type it is.
    rows = [%{"_type" => "open"}, %{"_type" => "shut"}, %{"$enc" => "sealed"}]
    findings = Enum.map(~w(/rows /rows/0/side /rows/1 /rows/1/code /rows/2), &at/1)
    assert shown(fields, %{"rows" => rows}, findings, stranger()) == ["/rows", "/rows/0/side"]
    assert length(shown(fields, %{"rows" => rows}, findings, admin())) == 5
  end

  test "an encrypted field inside an object is dropped, its siblings are not" do
    fields = [
      %{
        "name" => "seo",
        "type" => "composite",
        "fields" => [
          %{"name" => "title", "type" => "string"},
          %{"name" => "code", "type" => "string", "encrypted" => true}
        ]
      }
    ]

    findings = [at("/seo"), at("/seo/title"), at("/seo/code")]

    for content <- [%{}, %{"seo" => %{}}, %{"seo" => %{"code" => "plain"}}] do
      assert shown(fields, content, findings, stranger()) == ["/seo", "/seo/title"]
    end
  end

  test "a field the schema does not declare, or below an unknown item type, is dropped" do
    fields = [
      %{
        "name" => "rows",
        "type" => "arrayOf",
        "of" => [
          %{
            "name" => "a",
            "type" => "composite",
            "fields" => [%{"name" => "side", "type" => "string"}]
          },
          %{"name" => "b", "type" => "composite", "fields" => []}
        ]
      },
      %{
        "name" => "cover",
        "type" => "image",
        "fields" => [%{"name" => "alt", "type" => "string"}]
      }
    ]

    content = %{"rows" => [%{"_type" => "z"}], "cover" => %{"hotspot" => %{}}}
    # The item itself is in the list the caller reads; an image's crop box is the image's.
    kept = ["/title", "/rows/0", "/cover/hotspot/x"]
    dropped = ["/nowhere", "/rows/0/side", "/cover/nowhere"]
    assert shown(fields, content, Enum.map(kept ++ dropped, &at/1), stranger()) == kept
  end

  test "an item of the wrong shape or type is listed beside an encrypted item type" do
    member = &%{"name" => &1, "type" => "composite", "fields" => [%{"name" => &2}]}

    fields = [
      %{
        "name" => "rows",
        "type" => "arrayOf",
        "of" => [member.("open", "side"), Map.put(member.("shut", "code"), "encrypted", true)]
      }
    ]

    items = [
      {%{"_type" => "typo"}, :unknown_type, true},
      {"not an object", :expected_object, true},
      {nil, :expected_object, true},
      # A sealed item is a map that names no type; one that does is still sealed.
      {%{"_bpenc" => 2, "ct" => "x"}, :missing_type, false},
      {%{"_bpenc" => 2, "ct" => "x", "_type" => "typo"}, :unknown_type, false},
      {%{"_type" => "shut"}, :required, false},
      # Another rule's finding at the item may speak of the encrypted type's fields.
      {%{"_type" => "typo"}, :json_schema, false},
      {%{"_type" => "typo"}, :cross_validation, false}
    ]

    content = %{"rows" => Enum.map(items, &elem(&1, 0))}

    findings =
      for {{_, code, _}, i} <- Enum.with_index(items), do: at("/rows/#{i}", %{code: code})

    listed = for {{_, _, true}, i} <- Enum.with_index(items), do: "/rows/#{i}"

    assert shown(fields, content, findings, stranger()) == listed
    # Below such an item, and where the list holds none, nothing is known.
    unknown = [at("/rows/0/code"), at("/rows/99", %{code: :unknown_type})]
    assert shown(fields, content, unknown, stranger()) == []
  end

  test "a cross-field rule may name a part of a list's items that no field declares" do
    alt = %{"name" => "alt", "type" => "string"}
    rows = %{"type" => "composite", "fields" => [%{"name" => "side", "type" => "string"}]}

    lists = [
      {"authors._ref", %{"type" => "reference"}},
      {"authors._ref", [%{"name" => "a", "type" => "reference"}, Map.put(rows, "name", "b")]},
      {"labels.nob", %{"type" => "localizedText", "languages" => ["nob"]}},
      {"slugs.current", %{"type" => "slug"}},
      {"images.asset._ref", %{"type" => "image"}},
      {"images.hotspot.x", %{"type" => "image", "fields" => [alt]}},
      {"matrix.side", %{"type" => "arrayOf", "of" => rows}}
    ]

    for {name, of} <- lists, items <- [nil, [], [%{}]] do
      assert names_shown?(name, of, items), "#{name} in #{inspect(of)}"
    end
  end

  test "a part of a list's items is not named when the caller may not read it" do
    private = %{"name" => "note", "type" => "string", "private" => true}
    encrypted = %{"name" => "note", "type" => "string", "encrypted" => true}
    callout = %{"name" => "callout", "fields" => [%{private | "name" => "text"}]}
    text = %{"type" => "richText", "editor" => "blocks", "blocks" => %{"of" => [callout]}}
    with_body = %{"type" => "composite", "fields" => [Map.put(text, "name", "body")]}
    asset = %{private | "name" => "asset"}

    lists =
      [
        {"list._ref", %{"type" => "reference", "encrypted" => true}},
        {"list._ref", %{"type" => "reference", "private" => true}},
        {"list._ref", %{"type" => "reference", "readable_by" => [@owner]}},
        {"list._ref",
         [
           %{"name" => "a", "type" => "reference"},
           %{"name" => "b", "type" => "reference", "encrypted" => true}
         ]},
        {"list.asset._ref", %{"type" => "image", "fields" => [asset]}},
        {"list.text", text},
        {"list.text", %{"type" => "arrayOf", "of" => text}},
        {"list.text", [%{"name" => "a", "type" => "image"}, Map.put(text, "name", "b")]},
        {"list.body.text", %{"type" => "arrayOf", "of" => with_body}},
        {"list.body.text", with_body},
        {"list.note", %{"type" => "composite", "fields" => []}},
        {"list.nowhere", %{"type" => "image", "fields" => [private]}}
      ] ++
        for hidden <- [private, encrypted], type <- ["composite", "image"] do
          of = %{"type" => type, "fields" => [hidden]}
          {"list.note", if(type == "image", do: of, else: %{"type" => "arrayOf", "of" => of})}
        end

    for {name, of} <- lists, items <- [nil, [], [%{}]] do
      refute names_shown?(name, of, items), "#{name} in #{inspect(of)}"
    end
  end

  test "a list among a list's item types is judged with the other item types" do
    string = &%{"name" => &1, "type" => "string"}
    object = &%{"name" => &1, "type" => "composite", "fields" => &2}
    callout = %{"name" => "callout", "fields" => [Map.put(string.("text"), "private", true)]}
    blocks = %{"type" => "richText", "editor" => "blocks", "blocks" => %{"of" => [callout]}}
    # Beside the lists below: an item type whose own `body` a rule may name.
    plain = object.("a", [%{"name" => "body", "type" => "arrayOf", "of" => %{"type" => "image"}}])
    list = &%{"name" => "b", "type" => "arrayOf", "of" => &1}

    hidden = [
      {"list.body.text", list.(object.("c", [Map.put(blocks, "name", "body")]))},
      {"list.body.text.current", list.(object.("c", [Map.put(blocks, "name", "body")]))},
      {"list.body.text", Map.put(list.(object.("c", [string.("body")])), "encrypted", true)},
      {"list.body.text", list.(Map.put(object.("c", [string.("body")]), "encrypted", true))}
    ]

    for {name, other} <- hidden,
        of <- [[plain, other], [other, plain]],
        items <- [nil, [], [%{}]] do
      refute names_shown?(name, of, items), "#{name} in #{inspect(of)}"
    end

    for other <- [list.(object.("c", [string.("body")])), list.(object.("c", [string.("side")]))] do
      assert names_shown?("list.body.text", [plain, other], [])
    end
  end

  # Whether a stranger sees a rule on `open` and `name`, a path into a list of `of`.
  defp names_shown?(name, of, items) do
    [list | _] = String.split(name, ".")
    fields = [%{"name" => "open"}, %{"name" => list, "type" => "arrayOf", "of" => of}]
    finding = at("/open", %{code: :cross_validation, params: %{fields: ["open", name]}})
    shown(fields, %{list => items}, [finding], stranger()) == ["/open"]
  end
end
