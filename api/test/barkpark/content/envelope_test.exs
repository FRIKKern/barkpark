defmodule Barkpark.Content.EnvelopeTest do
  use Barkpark.DataCase, async: true
  alias Barkpark.Content
  alias Barkpark.Content.{CallerContext, Envelope, SchemaDefinition}
  alias Barkpark.Crypto.FieldCipher
  alias BarkparkWeb.Studio.StudioLive.ViewerClamp

  setup do
    {:ok, doc} =
      Content.create_document(
        "post",
        %{
          "doc_id" => "env-1",
          "title" => "Hello",
          "content" => %{"body" => "hi", "tags" => ["a"]}
        },
        "test"
      )

    %{doc: doc}
  end

  test "renders flat envelope with reserved underscore keys", %{doc: doc} do
    env = Envelope.render(doc)
    assert env["_id"] == doc.doc_id
    assert env["_type"] == "post"
    assert env["_rev"] == doc.rev
    assert env["_draft"] == true
    assert env["_publishedId"] == "env-1"
    assert env["title"] == "Hello"
    assert env["body"] == "hi"
    assert env["tags"] == ["a"]
    assert is_binary(env["_createdAt"])
    assert String.ends_with?(env["_createdAt"], "Z")
  end

  test "no nested `content` key in output", %{doc: doc} do
    env = Envelope.render(doc)
    refute Map.has_key?(env, "content")
    refute Map.has_key?(env, :content)
  end

  test "user fields cannot override reserved keys" do
    {:ok, d} =
      Content.create_document(
        "post",
        %{"doc_id" => "env-2", "title" => "X", "content" => %{"_id" => "HIJACK"}},
        "test"
      )

    env = Envelope.render(d)
    assert env["_id"] == d.doc_id
    refute env["_id"] == "HIJACK"
  end

  test "Paper envelopes promote every legacy body shape to canonical blocks", %{doc: doc} do
    nested = [%{"type" => "heading", "text" => "Nested"}]
    bare = [%{"type" => "divider"}]

    assert Envelope.render(%{doc | type: "paper", content: %{"body" => %{"blocks" => nested}}})[
             "blocks"
           ] == nested

    assert Envelope.render(%{doc | type: "paper", content: %{"body" => bare}})["blocks"] == bare

    assert [%{"type" => "heading", "text" => "Markdown"} | _] =
             Envelope.render(%{doc | type: "paper", content: %{"body" => "# Markdown"}})[
               "blocks"
             ]
  end

  test "Paper top-level blocks stay authoritative and non-Papers are not promoted", %{doc: doc} do
    nested = [%{"type" => "divider"}]
    content = %{"blocks" => [], "body" => %{"blocks" => nested}}

    assert Envelope.render(%{doc | type: "paper", content: content})["blocks"] == []

    refute Map.has_key?(
             Envelope.render(%{doc | type: "post", content: %{"body" => nested}}),
             "blocks"
           )
  end

  test "Paper promotion cannot resurrect a redacted private body", %{doc: doc} do
    schema = schema_with([%{"name" => "body", "type" => "string", "private" => true}])
    paper = %{doc | type: "paper", content: %{"body" => "# Secret"}}

    rendered = Envelope.render(paper, schema, CallerContext.anonymous())
    refute Map.has_key?(rendered, "body")
    refute Map.has_key?(rendered, "blocks")
  end

  test "Paper promotion cannot resurrect redacted canonical blocks from body", %{doc: doc} do
    schema = schema_with([%{"name" => "blocks", "type" => "array", "private" => true}])
    blocks = [%{"type" => "heading", "text" => "Secret"}]

    paper = %{
      doc
      | type: "paper",
        content: %{"blocks" => blocks, "body" => %{"blocks" => blocks}}
    }

    rendered = Envelope.render(paper, schema, CallerContext.anonymous())
    refute Map.has_key?(rendered, "blocks")
  end

  test "body-only Paper promotion obeys private destination visibility", %{doc: doc} do
    schema = schema_with([%{"name" => "blocks", "type" => "array", "private" => true}])
    blocks = [%{"type" => "heading", "text" => "Legacy secret"}]
    paper = %{doc | type: "paper", content: %{"body" => %{"blocks" => blocks}}}

    rendered = Envelope.render(paper, schema, CallerContext.anonymous())
    refute Map.has_key?(rendered, "blocks")
  end

  test "Paper promotion redacts the source and destination block fields", %{doc: doc} do
    source_secret = %{"name" => "body_note", "type" => "string", "private" => true}
    destination_secret = %{"name" => "blocks_note", "type" => "string", "private" => true}

    schema =
      schema_with([
        %{
          "name" => "body",
          "type" => "richText",
          "blocks" => %{"of" => [%{"name" => "card", "fields" => [source_secret]}]}
        },
        %{
          "name" => "blocks",
          "type" => "arrayOf",
          "of" => %{"type" => "object", "fields" => [destination_secret]}
        }
      ])

    public_block = %{"id" => "card-1", "type" => "card", "label" => "Public"}
    block = Map.merge(public_block, %{"body_note" => "source", "blocks_note" => "destination"})
    paper = %{doc | type: "paper", content: %{"body" => %{"blocks" => [block]}}}

    rendered = Envelope.render(paper, schema)
    assert rendered["body"]["blocks"] == [Map.put(public_block, "blocks_note", "destination")]
    assert rendered["blocks"] == [public_block]

    assert Envelope.render(paper, schema, %CallerContext{is_admin: true})["blocks"] == [block]
    assert Envelope.render(paper, schema, :internal)["blocks"] == [block]
  end

  test "preview paths honor every rich-text block type and polymorphic array member" do
    public_fields = [
      %{"name" => "label", "type" => "string"},
      %{"name" => "secret", "type" => "string", "readable_by" => ["preview-reader"]}
    ]

    private_fields = [
      %{"name" => "label", "type" => "string"},
      %{"name" => "secret", "type" => "string", "private" => true}
    ]

    members = [
      %{"name" => "card", "type" => "object", "fields" => public_fields},
      %{"name" => "note", "type" => "object", "fields" => private_fields}
    ]

    schema =
      schema_with([
        %{"name" => "body", "type" => "richText", "blocks" => %{"of" => members}},
        %{"name" => "items", "type" => "arrayOf", "of" => members}
      ])

    viewer = %CallerContext{user_id: "preview-reader"}

    for prefix <- ["body.blocks.0", "body.0", "items.0"] do
      refute Envelope.content_field_readable?(schema, prefix <> ".secret", viewer)
      assert Envelope.content_field_readable?(schema, prefix <> ".label", viewer)
    end
  end

  for prefix <- ~w(blocks.+0 items.+0 matrix.0.1 matrix.+0.+1 entries.+0.blocks.+1) do
    test "preview path #{prefix} checks the visibility of the indexed field" do
      fields = [
        %{"name" => "secret", "type" => "string", "private" => true},
        %{"name" => "label", "type" => "string"}
      ]

      item = %{"name" => "card", "type" => "object", "fields" => fields}
      array = %{"type" => "array", "of" => item}
      rich_text = %{"type" => "richText", "blocks" => %{"of" => [item]}}

      schema =
        schema_with([
          Map.put(rich_text, "name", "blocks"),
          Map.put(array, "name", "items"),
          %{"name" => "matrix", "type" => "array", "of" => array},
          %{"name" => "entries", "type" => "arrayOf", "of" => [rich_text]}
        ])

      viewer = CallerContext.anonymous()
      prefix = unquote(prefix)

      refute Envelope.content_field_readable?(schema, prefix <> ".secret", viewer)
      assert Envelope.content_field_readable?(schema, prefix <> ".label", viewer)
    end
  end

  test "polymorphic rich text members redact private block fields on Envelope and Desk" do
    secret = %{"name" => "note", "type" => "string", "private" => true}

    rich_text = %{
      "name" => "story",
      "type" => "richText",
      "format" => "portableDoc",
      "blocks" => %{"of" => [%{"name" => "card", "fields" => [secret]}]}
    }

    object = %{
      "name" => "summary",
      "type" => "object",
      "fields" => [%{"name" => "note", "type" => "string"}]
    }

    schema = schema_with([%{"name" => "items", "type" => "arrayOf", "of" => [object, rich_text]}])
    block = %{"type" => "card", "id" => "card-1", "label" => "Public label"}
    story = %{"_type" => "story", "_key" => "rich-1", "blocks" => [block]}
    summary = %{"_type" => "summary", "_key" => "obj-1", "note" => "Public note"}

    content = %{
      "items" => [summary, put_in(story["blocks"], [Map.put(block, "note", "Private note")])]
    }

    expected = %{"items" => [summary, story]}
    viewer = CallerContext.anonymous()
    projected = ViewerClamp.for_viewer(%{content: content}, schema, viewer)

    assert {Envelope.redact(content, schema, viewer, nil), projected.content} ==
             {expected, expected}
  end

  test "an object with stray of metadata still checks its numeric child keys" do
    secret = %{"name" => "secret", "type" => "string", "private" => true}
    public = %{"name" => "label", "type" => "string"}

    schema =
      schema_with([
        %{
          "name" => "rooms",
          "type" => "object",
          "fields" => [%{"name" => "0", "type" => "object", "fields" => [secret, public]}],
          "of" => %{"type" => "object"}
        }
      ])

    viewer = CallerContext.anonymous()
    refute Envelope.content_field_readable?(schema, "rooms.0.secret", viewer)
    assert Envelope.content_field_readable?(schema, "rooms.0.label", viewer)
  end

  test "redaction prefers an exact array member name to an earlier type alias" do
    secret = %{"name" => "note", "type" => "string", "private" => true}

    schema =
      schema_with([
        %{
          "name" => "items",
          "type" => "arrayOf",
          "of" => [
            %{"name" => "public", "type" => "object"},
            %{"name" => "object", "type" => "object", "fields" => [secret]}
          ]
        }
      ])

    public = %{"_type" => "public", "note" => "Public note"}
    protected = %{"_type" => "object", "note" => "Private note"}
    content = %{"items" => [public, protected]}

    assert Envelope.redact(content, schema, CallerContext.anonymous(), nil) ==
             %{"items" => [public, %{"_type" => "object"}]}
  end

  test "API and Desk projection strip private fields from inline rich text objects", %{doc: doc} do
    secret = %{"name" => "note", "type" => "string", "private" => true}

    schema =
      schema_with([
        %{
          "name" => "story",
          "type" => "richText",
          "format" => "portableDoc",
          "blocks" => %{
            "of" => [%{"name" => "card", "fields" => [secret]}],
            "inline" => [%{"name" => "marker", "fields" => [secret]}]
          }
        }
      ])

    inline = %{"type" => "marker", "label" => "Public inline"}
    prose = %{"type" => "paragraph", "id" => "p", "content" => [inline]}
    card = %{"type" => "card", "id" => "c", "label" => "Public card"}
    story = %{"blocks" => [prose, card]}

    stored = %{
      "blocks" => [
        %{prose | "content" => [Map.put(inline, "note", "Private inline")]},
        Map.put(card, "note", "Private card")
      ]
    }

    viewer = CallerContext.anonymous()
    doc = %{doc | content: %{"story" => stored}}

    assert Envelope.redact(doc.content, schema, viewer, nil)["story"] == story
    assert Envelope.render(doc, schema, viewer)["story"] == story
    assert ViewerClamp.for_viewer(doc, schema, viewer).content["story"] == story

    [field] = schema.fields
    inline_only = schema_with([update_in(field["blocks"], &Map.delete(&1, "of"))])
    [rendered] = Envelope.render_many_by_type([doc], fn _type -> inline_only end, viewer)
    assert hd(rendered["story"]["blocks"]) == prose
  end

  test "preview paths honor inline rich text field visibility" do
    fields = [
      %{"name" => "note", "type" => "string", "private" => true},
      %{"name" => "label", "type" => "string"}
    ]

    schema =
      schema_with([
        %{
          "name" => "story",
          "type" => "richText",
          "format" => "portableDoc",
          "blocks" => %{
            "of" => [%{"name" => "card", "fields" => []}],
            "inline" => [%{"name" => "marker", "fields" => fields}]
          }
        }
      ])

    viewer = CallerContext.anonymous()

    for prefix <- ~w(story.blocks.0.content.0 story.0.children.+0 story.0) do
      refute Envelope.content_field_readable?(schema, prefix <> ".note", viewer)
      assert Envelope.content_field_readable?(schema, prefix <> ".label", viewer)
    end
  end

  # ── Phase 3: field-visibility redaction ─────────────────────────────────────

  defp schema_with(fields), do: %SchemaDefinition{name: "post", fields: fields}

  defp admin, do: %CallerContext{principal_type: :api_token, is_admin: true}

  test "no-private-fields case is byte-identical for a nil/anonymous caller", %{doc: doc} do
    # No schema => no per-field visibility declared => nothing to redact, so a
    # nil/anonymous caller still sees every (non-encrypted) field.
    base = Envelope.render(doc, nil, :internal)
    assert Envelope.render(doc, nil, nil) == base
    assert Envelope.render(doc) == base
  end

  test "nil caller FAILS CLOSED on a declared private field (WS-B root fix)", %{doc: doc} do
    schema = schema_with([%{"name" => "body", "private" => true}])
    # A nil caller is now the most restrictive anonymous principal — the private
    # field is DROPPED, not passed through (the WS-B fail-open bug).
    refute Map.has_key?(Envelope.render(doc, schema, nil), "body")
    # The explicit :internal sentinel is the only full-content bypass.
    assert Envelope.render(doc, schema, :internal)["body"] == "hi"
    # Non-private fields survive even for the nil caller.
    assert Envelope.render(doc, schema, nil)["title"] == "Hello"
  end

  test "admin caller sees all fields including private ones", %{doc: doc} do
    schema = schema_with([%{"name" => "body", "type" => "string", "private" => true}])
    env = Envelope.render(doc, schema, admin())
    assert env["body"] == "hi"
    assert env["title"] == "Hello"
  end

  test "non-admin caller is redacted from private fields", %{doc: doc} do
    schema = schema_with([%{"name" => "body", "type" => "string", "private" => true}])
    env = Envelope.render(doc, schema, CallerContext.anonymous())
    refute Map.has_key?(env, "body")
    # Non-private fields and reserved keys survive.
    assert env["title"] == "Hello"
    assert env["tags"] == ["a"]
    assert env["_id"] == doc.doc_id
  end

  test "visibility=\"private\" redacts for non-admin", %{doc: doc} do
    schema = schema_with([%{"name" => "body", "type" => "string", "visibility" => "private"}])
    refute Map.has_key?(Envelope.render(doc, schema, CallerContext.anonymous()), "body")
    assert Envelope.render(doc, schema, admin())["body"] == "hi"
  end

  test "encrypted fields default to private even without explicit private=true" do
    enc = FieldCipher.encrypt("ssn-9", "dataset:test")

    {:ok, doc} =
      Content.create_document(
        "post",
        %{"doc_id" => "env-enc", "title" => "E", "content" => %{"ssn" => enc, "body" => "ok"}},
        "test"
      )

    # No schema at all — the ciphertext guard is schema-free.
    non_admin = Envelope.render(doc, nil, CallerContext.anonymous())
    refute Map.has_key?(non_admin, "ssn")
    assert non_admin["body"] == "ok"

    # Admin still sees the (undecrypted) ciphertext envelope.
    assert Envelope.render(doc, nil, admin())["ssn"] == enc

    # No caller context => FAIL CLOSED: the ciphertext is dropped (anonymous).
    refute Map.has_key?(Envelope.render(doc), "ssn")
    # The explicit :internal sentinel is the writer/full-content path.
    assert Envelope.render(doc, nil, :internal)["ssn"] == enc
  end

  test "visibility=\"owner_only\" redacts unless caller is owner/admin", %{doc: doc} do
    schema = schema_with([%{"name" => "body", "type" => "string", "visibility" => "owner_only"}])
    # Phase 3 has no doc-owner column yet => conservative drop for any non-admin.
    refute Map.has_key?(Envelope.render(doc, schema, CallerContext.from_user("user_1")), "body")
    assert Envelope.render(doc, schema, admin())["body"] == "hi"
  end

  test "readable_by list allows specified callers only", %{doc: doc} do
    schema = schema_with([%{"name" => "body", "type" => "string", "readable_by" => ["user_123"]}])
    assert Envelope.render(doc, schema, CallerContext.from_user("user_123"))["body"] == "hi"
    refute Map.has_key?(Envelope.render(doc, schema, CallerContext.from_user("user_456")), "body")
  end

  test "readable_by matches an api token_id" do
    {:ok, doc} =
      Content.create_document(
        "post",
        %{"doc_id" => "env-tok", "title" => "T", "content" => %{"body" => "hi"}},
        "test"
      )

    schema =
      schema_with([
        %{"name" => "body", "type" => "string", "private" => true, "readable_by" => ["tok-7"]}
      ])

    ctx = %CallerContext{principal_type: :api_token, token_id: "tok-7"}
    assert Envelope.render(doc, schema, ctx)["body"] == "hi"

    other = %CallerContext{principal_type: :api_token, token_id: "tok-8"}
    refute Map.has_key?(Envelope.render(doc, schema, other), "body")
  end

  test "unknown fields in envelope are kept (only schema-defined fields redacted)", %{doc: doc} do
    # Schema declares only `body` private; `tags` is undeclared => public.
    schema = schema_with([%{"name" => "body", "type" => "string", "private" => true}])
    env = Envelope.render(doc, schema, CallerContext.anonymous())
    refute Map.has_key?(env, "body")
    assert env["tags"] == ["a"]
    assert env["title"] == "Hello"
  end

  # ── field_readable?/3: the filter/order oracle guard (WS-B MEDIUM-4) ─────────

  test "field_readable? denies a private field to a non-admin caller" do
    schema = schema_with([%{"name" => "salary", "private" => true}])
    refute Envelope.field_readable?(schema, "salary", CallerContext.anonymous())
    refute Envelope.field_readable?(schema, "salary", CallerContext.from_user("u1"))
    assert Envelope.field_readable?(schema, "salary", admin())
  end

  test "field_readable? allows undeclared, promoted and reserved fields" do
    schema = schema_with([%{"name" => "salary", "private" => true}])
    ctx = CallerContext.anonymous()
    assert Envelope.field_readable?(schema, "tags", ctx)
    assert Envelope.field_readable?(schema, "title", ctx)
    assert Envelope.field_readable?(schema, "status", ctx)
    assert Envelope.field_readable?(schema, "_id", ctx)
  end

  test "REST bare status is readable while authored status follows the schema" do
    schema = schema_with([%{"name" => "status", "visibility" => "private"}])
    ctx = CallerContext.anonymous()

    assert Envelope.rest_field_readable?(schema, "status", ctx)
    refute Envelope.rest_field_readable?(schema, "content.status", ctx)
    refute Envelope.field_readable?(schema, "status", ctx)
    refute Envelope.content_field_readable?(schema, "status", ctx)
  end

  test "field_readable? resolves a nested path against its top-level parent" do
    schema = schema_with([%{"name" => "meta", "private" => true}])
    ctx = CallerContext.anonymous()
    refute Envelope.field_readable?(schema, "meta.seo", ctx)
    refute Envelope.field_readable?(schema, "content.meta.seo", ctx)
  end

  test "field_readable? fails closed for a nil or unexpected caller; :internal stays unrestricted" do
    schema = schema_with([%{"name" => "salary", "private" => true}])
    # nil caller ⇒ FAIL CLOSED (the most restrictive anonymous principal). The
    # WS-B-class fail-open (nil ⇒ true) is gone: a caller-less call can no longer
    # slip a private field into a WHERE/ORDER clause.
    refute Envelope.field_readable?(schema, "salary", nil)
    # Explicit internal/full-content sentinel ⇒ unrestricted.
    assert Envelope.field_readable?(schema, "salary", :internal)
    # Catch-all: ANY unexpected caller shape fails closed too (first-ever pin —
    # this clause had zero coverage before the ctx-s3 flip).
    refute Envelope.field_readable?(schema, "salary", :unexpected_atom)
  end

  # ── render_many_by_type: multi-type search surfaces (Phase 3 leak fix) ───────

  test "render_many_by_type drops a non-encrypted private field per doc.type", %{doc: post} do
    {:ok, author} =
      Content.create_document(
        "author",
        %{"doc_id" => "auth-1", "title" => "A", "content" => %{"ssn" => "123-45-6789"}},
        "test"
      )

    # Distinct schema per type: `post.body` private, `author.ssn` private. Neither
    # field is encrypted — the schema-free ciphertext guard alone would NOT drop them.
    resolver = fn
      "post" ->
        schema_with([%{"name" => "body", "type" => "string", "private" => true}])

      "author" ->
        %SchemaDefinition{name: "author", fields: [%{"name" => "ssn", "private" => true}]}

      _ ->
        nil
    end

    [post_env, author_env] =
      Envelope.render_many_by_type([post, author], resolver, CallerContext.anonymous())

    # Each private field dropped under its own type's schema.
    refute Map.has_key?(post_env, "body")
    refute Map.has_key?(author_env, "ssn")
    # Public fields survive on both.
    assert post_env["tags"] == ["a"]
    assert author_env["title"] == "A"
  end

  test "render_many_by_type redacts as render/3 does, the first declaration of a name winning",
       %{doc: post} do
    {:ok, post2} =
      Content.create_document(
        "post",
        %{
          "doc_id" => "env-4",
          "title" => "Z",
          "content" => %{
            "body" => "b",
            "tags" => ["t"],
            "meta" => %{"secret" => "s", "open" => "o"}
          }
        },
        "test"
      )

    # `body` is declared twice, private first; `tags` as an atom-keyed map;
    # `meta` with a private kid.
    schema =
      schema_with([
        %{"name" => "body", "private" => true},
        %{"name" => "body"},
        %{name: "tags", private: true},
        %{
          "name" => "meta",
          "type" => "object",
          "fields" => [%{"name" => "secret", "private" => true}, %{"name" => "open"}]
        }
      ])

    ctx = CallerContext.anonymous()
    many = Envelope.render_many_by_type([post, post2], fn _ -> schema end, ctx)

    assert many == Enum.map([post, post2], &Envelope.render(&1, schema, ctx))
    refute Map.has_key?(Enum.at(many, 1), "body")
    refute Map.has_key?(Enum.at(many, 1), "tags")
    assert Enum.at(many, 1)["meta"] == %{"open" => "o"}
  end

  test "render_many_by_type on a schema that restricts nothing and declares no object kids drops only ciphertext",
       %{doc: post} do
    enc = FieldCipher.encrypt("ssn-9", "dataset:test")

    # Built in memory: the write path refuses a ciphertext it did not seal.
    doc = %{
      post
      | doc_id: "env-5",
        content: %{
          "body" => "b",
          "tags" => ["t", %{"_bpenc" => 1}],
          "meta" => %{"inner" => %{"_bpenc" => 1}},
          "ssn" => enc,
          "undeclared" => enc,
          "plain" => 1.5
        }
    }

    # Kidless declarations: a scalar, an array of scalars, an array whose
    # item shape has no kids, and an object with no declared kids.
    plain =
      schema_with([
        %{"name" => "body"},
        %{"name" => "tags", "type" => "array", "of" => [%{"type" => "string"}]},
        %{"name" => "list", "type" => "arrayOf", "of" => %{"type" => "string"}},
        %{"name" => "meta", "type" => "object"},
        %{"name" => "ssn"}
      ])

    # The same with one object kid, which takes the full walk.
    walked =
      schema_with([
        %{"name" => "body"},
        %{"name" => "tags", "type" => "array", "of" => [%{"type" => "string"}]},
        %{"name" => "meta", "type" => "object", "fields" => [%{"name" => "inner"}]},
        %{"name" => "ssn"}
      ])

    ctx = CallerContext.anonymous()

    for schema <- [plain, walked], caller <- [ctx, nil] do
      [many] = Envelope.render_many_by_type([doc], fn _ -> schema end, caller)
      assert many == Envelope.render(doc, schema, caller)
    end

    [env] = Envelope.render_many_by_type([doc], fn _ -> plain end, ctx)
    refute Map.has_key?(env, "ssn")
    refute Map.has_key?(env, "undeclared")
    assert env["tags"] == ["t", %{"_bpenc" => 1}]
    assert env["meta"] == %{"inner" => %{"_bpenc" => 1}}
    assert env["_id"] == "env-5"

    # The declared kid holding ciphertext is dropped by the walk.
    [env] = Envelope.render_many_by_type([doc], fn _ -> walked end, ctx)
    assert env["meta"] == %{}
  end

  test "drops_ciphertext? is true for a caller without admin when a field at any depth is encrypted" do
    nested =
      schema_with([
        %{
          "name" => "meta",
          "type" => "object",
          "fields" => [%{"name" => "pin", "encrypted" => true}]
        }
      ])

    item =
      schema_with([
        %{
          "name" => "rows",
          "type" => "arrayOf",
          "of" => %{"type" => "object", "fields" => [%{"name" => "pin", "encrypted" => true}]}
        }
      ])

    top = schema_with([%{"name" => "ssn", "encrypted" => true}])

    for schema <- [nested, item, top] do
      assert Envelope.drops_ciphertext?(schema, CallerContext.anonymous())
      assert Envelope.drops_ciphertext?(schema, nil)
      refute Envelope.drops_ciphertext?(schema, admin())
      refute Envelope.drops_ciphertext?(schema, :internal)
    end

    refute Envelope.drops_ciphertext?(schema_with([%{"name" => "ssn", "private" => true}]), nil)
  end

  test "render_many_by_type leaves an admin unredacted", %{doc: post} do
    resolver = fn _ -> schema_with([%{"name" => "body", "private" => true}]) end
    [env] = Envelope.render_many_by_type([post], resolver, admin())
    assert env["body"] == "hi"
  end

  test "render_many_by_type resolves each distinct type exactly once (memoised)", %{doc: post} do
    {:ok, post2} =
      Content.create_document(
        "post",
        %{"doc_id" => "env-3", "title" => "Y", "content" => %{"body" => "yo"}},
        "test"
      )

    {:ok, agent} = Agent.start_link(fn -> [] end)

    resolver = fn type ->
      Agent.update(agent, fn calls -> [type | calls] end)
      schema_with([%{"name" => "body", "private" => true}])
    end

    Envelope.render_many_by_type([post, post2], resolver, CallerContext.anonymous())
    # Two "post" docs => the resolver is invoked once, not twice.
    assert Agent.get(agent, & &1) == ["post"]
  end

  describe "project/2 — the ?fields= allowlist (finder-latency fix)" do
    @rendered %{
      "_id" => "p1",
      "_type" => "paper",
      "_draft" => false,
      "_publishedId" => "p1",
      "_rev" => "r1",
      "_createdAt" => "2026-01-01T00:00:00Z",
      "_updatedAt" => "2026-01-02T00:00:00Z",
      "title" => "T",
      "description" => "D",
      "body_html" => String.duplicate("x", 40_000),
      "tags" => [%{"tag" => "a"}]
    }

    test "keeps only the requested fields plus the system identity keys" do
      [doc] = Envelope.project([@rendered], "title,description")

      assert doc["title"] == "T"
      assert doc["description"] == "D"
      # The 37KB nobody asked for is GONE — the whole point.
      refute Map.has_key?(doc, "body_html")
      refute Map.has_key?(doc, "tags")
      # System keys always ride along (addressable + cache-comparable hits).
      for k <- ~w(_id _type _draft _publishedId _rev _createdAt _updatedAt) do
        assert Map.has_key?(doc, k), "system key #{k} must survive projection"
      end
    end

    test "nil / empty / whitespace-only field lists are a byte-identical no-op" do
      assert Envelope.project([@rendered], nil) == [@rendered]
      assert Envelope.project([@rendered], "") == [@rendered]
      assert Envelope.project([@rendered], " , ,") == [@rendered]
    end

    test "unknown requested fields are simply absent — never an error" do
      [doc] = Envelope.project([@rendered], "title,not_a_field")
      assert doc["title"] == "T"
      refute Map.has_key?(doc, "not_a_field")
    end
  end

  describe "source_map/2 (task-f18edb4599e06308)" do
    test "maps each flat field to its {document, path} index", %{doc: doc} do
      rendered = Envelope.render(doc)
      map = Envelope.source_map(doc, rendered)

      assert [%{"_id" => "drafts.env-1", "_type" => "post"}] = map["documents"]
      title_path = ~s($['title'])
      assert title_idx = map["mappings"][title_path]["source"]["path"]
      assert Enum.at(map["paths"], title_idx) == title_path
      assert map["mappings"][title_path]["source"]["document"] == 0
    end

    test "a reserved key never appears in paths or mappings", %{doc: doc} do
      rendered = Envelope.render(doc)
      map = Envelope.source_map(doc, rendered)

      for reserved <- ~w(_id _type _rev _draft _publishedId _createdAt _updatedAt) do
        refute Enum.member?(map["paths"], ~s($['#{reserved}']))
        refute Map.has_key?(map["mappings"], ~s($['#{reserved}']))
      end
    end

    test "a field DROPPED by render/3's redaction never appears — same chokepoint, no drift" do
      {:ok, doc} =
        Content.create_document(
          "post",
          %{"doc_id" => "env-sm-redact", "title" => "T", "ssn" => "111-22-3333"},
          "test"
        )

      schema = %SchemaDefinition{
        name: "post",
        fields: [
          %SchemaDefinition.Field{name: "title", type: "string"},
          %SchemaDefinition.Field{name: "ssn", type: "string", private: true}
        ]
      }

      rendered = Envelope.render(doc, schema, CallerContext.anonymous())
      refute Map.has_key?(rendered, "ssn")

      map = Envelope.source_map(doc, rendered)
      refute Map.has_key?(map["mappings"], ~s($['ssn']))
      refute Enum.member?(map["paths"], ~s($['ssn']))
    end

    test "an envelope with no user-content keys returns nil" do
      doc = %Barkpark.Content.Document{doc_id: "env-sm-empty", type: "post"}
      assert Envelope.source_map(doc, %{}) == nil
    end
  end

  describe "source_map/2 nested values (task-651999345821b5dd)" do
    # An object field and an array's items are mapped too, as Sanity's source map maps
    # every leaf: a site can mark `seo.metaTitle` or one link's title click-to-edit.
    test "maps an object's fields and an array's items; a keyed item's source names its _key",
         %{doc: doc} do
      rendered =
        doc
        |> Envelope.render()
        |> Map.merge(%{
          "seo" => %{"metaTitle" => "Post 3", "_type" => "seo"},
          "links" => [
            %{"_key" => "l1", "_type" => "link", "title" => "Docs"},
            %{"_key" => "l2", "_type" => "link", "title" => "Related"}
          ],
          "tags" => ["a", "b"]
        })

      map = Envelope.source_map(doc, rendered)
      source = fn result -> Enum.at(map["paths"], map["mappings"][result]["source"]["path"]) end

      # The whole field is still one entry, as before.
      assert source.(~s($['seo'])) == ~s($['seo'])
      assert source.(~s($['seo']['metaTitle'])) == ~s($['seo']['metaTitle'])
      assert source.(~s($['links'][1])) == ~s{$['links'][?(@._key=='l2')]}
      assert source.(~s($['links'][1]['title'])) == ~s{$['links'][?(@._key=='l2')]['title']}
      assert source.(~s($['tags'][1])) == ~s($['tags'][1])
      assert map["mappings"][~s($['links'][0]['title'])]["source"]["document"] == 0
      # System keys are not mapped.
      refute Map.has_key?(map["mappings"], ~s($['seo']['_type']))
      refute Map.has_key?(map["mappings"], ~s($['links'][0]['_key']))
    end

    test "a document's nested entries stop at the cap", %{doc: doc} do
      rendered = Map.put(Envelope.render(doc), "list", Enum.map(1..3_000, &"item #{&1}"))
      map = Envelope.source_map(doc, rendered)

      nested =
        Enum.count(map["mappings"], fn {k, _} -> String.starts_with?(k, ~s($['list'][)) end)

      assert nested == 2_000
      assert Map.has_key?(map["mappings"], ~s($['list']))
    end
  end

  describe "source_map_many/2 (task-b54d854d43769266)" do
    setup do
      {:ok, doc2} =
        Content.create_document(
          "post",
          %{"doc_id" => "env-sm-many-2", "title" => "Second"},
          "test"
        )

      %{doc2: doc2}
    end

    test "each row's mapping addresses ITS OWN row index, not document 0 for every row", %{
      doc: doc,
      doc2: doc2
    } do
      rendered_list = [Envelope.render(doc), Envelope.render(doc2)]
      map = Envelope.source_map_many([doc, doc2], rendered_list)

      assert [
               %{"_id" => "drafts.env-1", "_type" => "post"},
               %{"_id" => "drafts.env-sm-many-2", "_type" => "post"}
             ] = map["documents"]

      row0_title = ~s($[0]['title'])
      row1_title = ~s($[1]['title'])
      assert map["mappings"][row0_title]["source"]["document"] == 0
      assert map["mappings"][row1_title]["source"]["document"] == 1
    end

    test "two rows sharing the SAME document still get independent addresses", %{doc: doc} do
      rendered = Envelope.render(doc)
      map = Envelope.source_map_many([doc, doc], [rendered, rendered])

      assert length(map["documents"]) == 2
      refute map["mappings"][~s($[0]['title'])] == map["mappings"][~s($[1]['title'])]
      assert map["mappings"][~s($[0]['title'])]["source"]["document"] == 0
      assert map["mappings"][~s($[1]['title'])]["source"]["document"] == 1
    end

    test "a row with no visible user-content key still gets a documents entry, keeping the " <>
           "index correspondence intact for the row after it",
         %{doc: doc, doc2: doc2} do
      map = Envelope.source_map_many([doc, doc2], [%{}, Envelope.render(doc2)])

      assert length(map["documents"]) == 2
      refute Map.has_key?(map["mappings"], ~s($[0]['title']))
      assert map["mappings"][~s($[1]['title'])]["source"]["document"] == 1
    end

    test "a reserved key never appears in any row's mapping", %{doc: doc, doc2: doc2} do
      rendered_list = [Envelope.render(doc), Envelope.render(doc2)]
      map = Envelope.source_map_many([doc, doc2], rendered_list)

      for row <- [0, 1],
          reserved <- ~w(_id _type _rev _draft _publishedId _createdAt _updatedAt) do
        refute Map.has_key?(map["mappings"], ~s($[#{row}]['#{reserved}']))
      end
    end

    test "an empty result list returns nil" do
      assert Envelope.source_map_many([], []) == nil
    end

    test "every row fully redacted (no visible fields anywhere) returns nil" do
      assert Envelope.source_map_many(
               [%Barkpark.Content.Document{doc_id: "a", type: "post"}],
               [%{}]
             ) == nil
    end
  end
end
