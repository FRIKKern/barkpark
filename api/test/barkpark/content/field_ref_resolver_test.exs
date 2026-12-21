defmodule Barkpark.Content.FieldRefResolverTest do
  use Barkpark.DataCase, async: true

  import Barkpark.TenancyFixtures

  alias Barkpark.Content.{Document, FieldRefResolver, ScheduledPublish, SchemaDefinition}
  alias Barkpark.Content.TitleDerivation
  alias Barkpark.{QueryCounter, Tenancy}

  setup do
    workspace = create_workspace!()
    project = create_project!(workspace)
    scope = scope!(workspace, project)
    schema!(scope)
    %{workspace: workspace, project: project, scope: scope}
  end

  defp scope!(workspace, project, slug \\ "production") do
    {:ok, dataset} = Tenancy.get_or_create_dataset(project, slug)
    %{workspace_id: workspace.id, project_id: project.id, dataset: slug, dataset_id: dataset.id}
  end

  defp schema!(scope, attrs \\ %{}) do
    fields = [%{"name" => "secret", "type" => "string", "visibility" => "private"}]
    defaults = %{name: "post", title: "Post", fields: fields, visibility: "public"}
    Repo.insert!(struct!(SchemaDefinition, scope |> Map.merge(defaults) |> Map.merge(attrs)))
  end

  defp source!(scope, id, content, attrs \\ %{}) do
    defaults = %{
      doc_id: id,
      type: "post",
      content: content,
      status: "published",
      rev: "rev-#{id}"
    }

    Repo.insert!(struct!(Document, scope |> Map.merge(defaults) |> Map.merge(attrs)))
  end

  defp ref(id, path \\ "/field", node_id \\ nil, type \\ "post") do
    %{
      "type" => "field-ref",
      "doc_id" => id,
      "doc_type" => type,
      "path" => path,
      "id" => node_id || "ref-#{id}"
    }
  end

  defp resolve(scope, page) do
    FieldRefResolver.resolve(page, scope.dataset,
      workspace_id: scope.workspace_id,
      project_id: scope.project_id
    )
  end

  defp schedule!(scope, id, seconds, status \\ "scheduled") do
    Repo.insert!(%ScheduledPublish{
      workspace_id: scope.workspace_id,
      project_id: scope.project_id,
      dataset: scope.dataset,
      type: "post",
      doc_id: id,
      status: status,
      principal_type: "api_token",
      principal_id: Ecto.UUID.generate(),
      publish_at: DateTime.add(DateTime.utc_now(), seconds, :second)
    })
  end

  for count <- [1, 100] do
    test "one SQL statement for #{count} targets, with values and frozen revisions", %{
      scope: scope
    } do
      ids = Enum.map(1..unquote(count), &"doc-#{&1}")
      for id <- ids, do: source!(scope, id, %{"field" => id})
      page = %{"body" => %{"blocks" => Enum.map(ids, &ref/1)}}

      {result, queries} = QueryCounter.count(fn -> resolve(scope, page) end)
      assert queries <= 4
      assert queries == 1
      assert {:ok, %{values: values, source_revisions: revisions}} = result
      assert values == Map.new(ids, &{"ref-#{&1}", &1})
      assert revisions == Map.new(ids, &{&1, "rev-#{&1}"})
    end
  end

  test "four batches cover 100 targets across four depths", %{scope: scope} do
    for branch <- 1..25, depth <- 1..4 do
      field = if depth == 4, do: branch, else: ref("#{branch}-#{depth + 1}")
      source!(scope, "#{branch}-#{depth}", %{"field" => field})
    end

    page = for branch <- 1..25, do: ref("#{branch}-1")
    assert {{:ok, result}, 4} = QueryCounter.count(fn -> resolve(scope, page) end)
    assert result.values == Map.new(1..25, &{"ref-#{&1}-1", &1})
    assert map_size(result.source_revisions) == 100
    assert result.source_revisions["25-4"] == "rev-25-4"
  end

  test "each batch fetches only the requested ID and type pairs across four depths", %{
    scope: scope
  } do
    schema!(scope, %{name: "book"})

    for depth <- 1..4, type <- ["post", "book"] do
      id = "#{type}-#{depth}"
      next = if depth == 4, do: type, else: ref("#{type}-#{depth + 1}", "/field", nil, type)
      source!(scope, id, %{"field" => next}, %{type: type})
      other = if type == "book", do: "post", else: "book"
      source!(scope, id, %{"field" => "unrequested"}, %{type: other})
    end

    # Count PostgreSQL rows before any Elixir-side filtering.
    tag = make_ref()
    owner = self()

    :ok =
      :telemetry.attach(
        tag,
        [:barkpark, :repo, :query],
        fn
          _, _, %{result: {:ok, %{num_rows: count}}}, _ when self() == owner ->
            send(owner, {tag, count})

          _, _, _, _ ->
            :ok
        end,
        nil
      )

    try do
      page = [ref("post-1"), ref("book-1", "/field", nil, "book")]
      assert {{:ok, result}, 4} = QueryCounter.count(fn -> resolve(scope, page) end)
      assert result.values == %{"ref-post-1" => "post", "ref-book-1" => "book"}
      for _ <- 1..4, do: assert_received({^tag, 2})
    after
      :telemetry.detach(tag)
    end
  end

  test "a fifth hop fails without a fifth query, even with a shorter route to the leaf", %{
    scope: scope
  } do
    for depth <- 1..4, do: source!(scope, "#{depth}", %{"field" => ref("#{depth + 1}")})
    source!(scope, "5", %{"field" => "end"})

    for page <- [[ref("1")], [ref("5"), ref("1")]] do
      assert {{:error, {:max_depth, 4}}, 4} = QueryCounter.count(fn -> resolve(scope, page) end)
    end
  end

  test "the page limit counts distinct paths and includes transitive targets", %{scope: scope} do
    page = for index <- 1..101, do: ref("many", "/#{index}", "id-#{index}")

    assert {{:error, {:too_many_targets, 100}}, 0} =
             QueryCounter.count(fn -> resolve(scope, page) end)

    source!(scope, "parent", %{"field" => Enum.take(page, 100)})

    assert {{:error, {:too_many_targets, 100}}, 1} =
             QueryCounter.count(fn -> resolve(scope, ref("parent")) end)
  end

  test "same source at different paths and shared targets are not cycles", %{scope: scope} do
    legacy = %{"type" => "field-reference", "value" => ref("missing")}
    source!(scope, "item", %{"field" => [ref("item", "/price"), legacy], "price" => 19})
    source!(scope, "other", %{"field" => %{"price" => ref("item", "/price")}})
    page = [ref("item"), ref("other"), ref("item", "/field", "again")]

    assert {{:ok, result}, 1} = QueryCounter.count(fn -> resolve(scope, page) end)

    assert result.values == %{
             "ref-item" => [19, legacy],
             "again" => [19, legacy],
             "ref-other" => %{"price" => 19}
           }

    assert result.source_revisions == %{"item" => "rev-item", "other" => "rev-other"}
  end

  test "legacy field-reference is opaque and costs no queries", %{scope: scope} do
    legacy = %{"type" => "field-reference", "value" => ref("missing")}

    assert QueryCounter.count(fn -> resolve(scope, [legacy]) end) ==
             {{:ok, %{values: %{}, source_revisions: %{}}}, 0}
  end

  test "cycles report the closed target chain, including direct loops", %{scope: scope} do
    source!(scope, "first", %{"field" => ref("second")})
    source!(scope, "second", %{"field" => ref("first")})
    source!(scope, "self", %{"field" => ref("self")})
    first = {"post", "first", "/field"}
    second = {"post", "second", "/field"}
    assert {:error, {:cycle, [^first, ^second, ^first]}} = resolve(scope, ref("first"))
    assert {:error, {:cycle, [target, target]}} = resolve(scope, ref("self"))
  end

  test "JSON Pointer preserves object keys, escapes, empty tokens, arrays and JSON null", %{
    scope: scope
  } do
    content = %{
      "a/b" => %{"~key" => [%{"01" => false}, nil]},
      "" => 0,
      "~1" => "literal",
      "*" => [1]
    }

    source!(scope, "item", content)
    paths = ["", "/a~1b/~0key/0/01", "/a~1b/~0key/1", "/", "/~01", "/*"]
    page = for path <- paths, do: ref("item", path, "node#{path}")
    assert {:ok, result} = resolve(scope, page)

    assert result.values ==
             Map.new(Enum.zip(paths, [content, false, nil, 0, "literal", [1]]), fn {path, value} ->
               {"node#{path}", value}
             end)
  end

  test "invalid escapes, missing keys, wildcards and noncanonical array indices are errors", %{
    scope: scope
  } do
    source!(scope, "item", %{"a" => [42]})

    for path <- ["a", "#/a", "/a~", "/~3"] do
      assert {:error, {:invalid_pointer, ^path}} = resolve(scope, ref("item", path))
    end

    for path <- ["/missing", "/a/0/key", "/a/*", "/a/-1", "/a/00", "/a/+0", "/a/1", "/a/-"] do
      assert {:error, {:unavailable_field, "item", ^path}} = resolve(scope, ref("item", path))
    end
  end

  test "rejects malformed nodes, duplicate node IDs, embedded values and scope overrides", %{
    scope: scope
  } do
    node = ref("source")

    for key <- ~w(id doc_type doc_id path) do
      assert {:error, :invalid_reference} = resolve(scope, Map.delete(node, key))
    end

    for key <- ~w(value workspace_id project_id dataset) do
      assert {:error, :invalid_reference} = resolve(scope, Map.put(node, key, "other"))
    end

    assert {:error, {:duplicate_id, "ref-source"}} = resolve(scope, [node, node])
  end

  test "missing and invalid caller scope never fall back to default or global rows", %{
    scope: scope
  } do
    for opts <- [
          [],
          [workspace_id: scope.workspace_id],
          [project_id: scope.project_id],
          [project_id: "bad", workspace_id: scope.workspace_id]
        ] do
      assert {:error, :invalid_scope} = FieldRefResolver.resolve(ref("item"), scope.dataset, opts)
    end
  end

  test "workspace, project, dataset and type must all match, including nested sources", ctx do
    foreign = create_workspace!()

    scopes = [
      scope!(foreign, create_project!(foreign)),
      scope!(ctx.workspace, create_project!(ctx.workspace)),
      scope!(ctx.workspace, ctx.project, "other")
    ]

    for other <- scopes do
      schema!(other)
      source!(other, "foreign", %{"field" => "hidden"})
      source!(other, "local", %{"field" => "wrong"})
    end

    source!(ctx.scope, "local", %{"field" => "right", "link" => ref("foreign")})
    assert {:ok, %{values: %{"ref-local" => "right"}}} = resolve(ctx.scope, ref("local"))
    assert {:error, {:unavailable, "foreign"}} = resolve(ctx.scope, ref("local", "/link"))

    assert {:error, {:unavailable, "local"}} =
             resolve(ctx.scope, ref("local", "/field", "node", "book"))
  end

  test "unknown, deleted, draft, unpublished and plugin-managed rows abort the entire page", %{
    scope: scope
  } do
    source!(scope, "ok", %{"field" => "safe"})
    source!(scope, "deleted", %{"field" => "gone"}) |> Repo.delete!()
    source!(scope, "drafts.only", %{"field" => "draft"}, %{status: "draft"})
    source!(scope, "drafts.prefixed", %{"field" => "bad"})
    source!(scope, "draft", %{"field" => "bad"}, %{status: "draft"})
    source!(scope, "archived", %{"field" => "bad"}, %{status: "archived"})
    source!(scope, "plugin", %{"field" => "hidden"}, %{plugin_managed: true})

    for id <- ~w(missing deleted only drafts.only drafts.prefixed draft archived plugin) do
      assert {:error, {:unavailable, ^id}} = resolve(scope, [ref("ok"), ref(id)])
    end
  end

  test "requires a public schema, an unowned row and a fully public field", %{scope: scope} do
    schema!(scope, %{name: "hidden", visibility: "private"})

    for type <- ["hidden", "unknown"] do
      source!(scope, type, %{"field" => "private"}, %{type: type})
      assert {:error, {:unavailable, ^type}} = resolve(scope, ref(type, "/field", "node", type))
    end

    owner = Barkpark.AccountsFixtures.register_user("#{Ecto.UUID.generate()}@example.org")
    source!(scope, "owned", %{"field" => "private"}, %{owner_id: owner.id})
    assert {:error, {:unavailable, "owned"}} = resolve(scope, ref("owned"))
    source!(scope, "mixed", %{"secret" => "hidden"}, %{title: "public"})
    assert {:ok, %{values: %{"ref-mixed" => "public"}}} = resolve(scope, ref("mixed", "/title"))

    for path <- ["/secret", ""] do
      assert {:error, {:unavailable_field, "mixed", ^path}} = resolve(scope, ref("mixed", path))
    end
  end

  test "a manifest cannot pin two source types under one document ID", %{scope: scope} do
    schema!(scope, %{name: "book"})
    book = ref("same", "/field", "book-ref", "book")
    source!(scope, "same", %{"field" => "book"}, %{type: "book", rev: "book-rev"})
    source!(scope, "same", %{"field" => book})
    assert {:ok, %{source_revisions: %{"same" => "book-rev"}}} = resolve(scope, book)
    assert {:error, {:ambiguous_source, "same"}} = resolve(scope, [book, ref("same")])
    assert {:error, {:ambiguous_source, "same"}} = resolve(scope, ref("same"))
  end

  test "redaction never silently drops a private descendant from a requested object", %{
    scope: scope
  } do
    hidden = %{"name" => "notes", "type" => "string", "visibility" => "owner_only"}
    fields = [%{"name" => "details", "type" => "object", "fields" => [hidden]}]
    schema!(scope, %{name: "book", fields: fields})

    source!(scope, "book", %{"details" => %{"notes" => "hidden", "year" => 2026}}, %{type: "book"})

    for path <- ["/details", "/details/notes"] do
      assert {:error, {:unavailable_field, "book", ^path}} =
               resolve(scope, ref("book", path, "node", "book"))
    end

    assert {:ok, %{values: %{"node" => 2026}}} =
             resolve(scope, ref("book", "/details/year", "node", "book"))
  end

  test "inlines named objects transitively inside array members at every hop", %{scope: scope} do
    fields = [
      %{"name" => "notes", "type" => "string", "private" => true},
      %{"name" => "pin", "type" => "string", "hidden" => true},
      %{"name" => "year", "type" => "integer"}
    ]

    schema!(scope, %{name: "details", kind: "object", fields: fields})

    schema!(scope, %{
      name: "edition",
      kind: "object",
      fields: [%{"name" => "info", "type" => "details"}]
    })

    editions = %{"name" => "editions", "type" => "arrayOf", "of" => %{"type" => "edition"}}

    schema!(scope, %{
      name: "book",
      fields: [editions],
      list_preview: %{"title" => "editions.0.info.pin"}
    })

    info = %{"notes" => "private", "pin" => "hidden", "year" => 2026}
    source!(scope, "book", %{"editions" => [%{"info" => info}]}, %{type: "book", title: "hidden"})

    for path <- [
          "",
          "/title",
          "/editions",
          "/editions/0/info",
          "/editions/0/info/notes",
          "/editions/0/info/pin"
        ] do
      assert {:error, {:unavailable_field, "book", ^path}} =
               resolve(scope, ref("book", path, "node", "book"))
    end

    source!(scope, "a", %{"field" => ref("b")})
    source!(scope, "b", %{"field" => ref("c")})
    source!(scope, "c", %{"field" => ref("book", "/editions/0/info/year", "node", "book")})

    assert {{:ok, %{values: %{"ref-a" => 2026}}}, 4} =
             QueryCounter.count(fn -> resolve(scope, ref("a")) end)
  end

  defp rich_text(name, blocks) do
    %{"name" => name, "type" => "richText", "format" => "portableText", "blocks" => blocks}
  end

  defp restricted_fields do
    [
      %{"name" => "secret", "type" => "string", "private" => true},
      %{"name" => "pin", "type" => "string", "hidden" => true},
      %{"name" => "label", "type" => "string"}
    ]
  end

  defp assert_rich_text_visibility(scope, body, nodes, prefix, restricted) do
    preview = prefix |> String.trim_leading("/") |> String.replace("/", ".")

    schema =
      schema!(scope, %{
        name: "story",
        fields: [body],
        list_preview: %{"title" => preview <> "." <> restricted}
      })

    content = %{"body" => nodes}
    assert %{"title" => ^restricted} = TitleDerivation.derive(%{"content" => content}, schema)
    source!(scope, "story", content, %{type: "story", title: restricted})

    for path <- [prefix <> "/" <> restricted, "/title", prefix, "/body"] do
      assert {:error, {:unavailable_field, "story", ^path}} =
               resolve(scope, ref("story", path, "node", "story"))
    end

    assert {{:ok, %{values: %{"node" => "public"}}}, 1} =
             QueryCounter.count(fn ->
               resolve(scope, ref("story", prefix <> "/label", "node", "story"))
             end)
  end

  for {restricted, flag} <- [{"secret", "private"}, {"pin", "hidden"}] do
    test "nested named blocks protect a #{flag} field and its derived title", %{
      scope: scope
    } do
      schema!(scope, %{name: "card", kind: "object", fields: restricted_fields()})
      inner = rich_text("details", %{"of" => [%{"name" => "card"}]})
      schema!(scope, %{name: "section", kind: "object", fields: [inner]})
      body = rich_text("body", %{"of" => [%{"name" => "section"}]})

      card = %{
        "_type" => "card",
        "secret" => "secret",
        "pin" => "pin",
        "label" => "public"
      }

      nodes = [%{"_type" => "section", "details" => [card]}]

      assert_rich_text_visibility(scope, body, nodes, "/body/0/details/0", unquote(restricted))
    end

    test "markDefs protect a #{flag} field and its derived title", %{scope: scope} do
      secret = %{"name" => "secret", "type" => "string", unquote(flag) => true}

      annotations = [
        %{"name" => "note", "fields" => [secret, %{"name" => "label", "type" => "string"}]},
        %{"name" => "link", "fields" => [%{"name" => "secret", "type" => "string"}]}
      ]

      body = rich_text("body", %{"annotations" => annotations})

      note = %{
        "_type" => "note",
        "_key" => "a",
        "secret" => "secret",
        "label" => "public"
      }

      link = %{"_type" => "link", "_key" => "b", "secret" => "public"}
      nodes = [%{"_type" => "block", "markDefs" => [note, link]}]

      assert_rich_text_visibility(scope, body, nodes, "/body/0/markDefs/0", "secret")

      assert {:ok, %{values: %{"node" => "public"}}} =
               resolve(scope, ref("story", "/body/0/markDefs/1/secret", "node", "story"))
    end
  end

  test "cyclic named rich-text vocabularies fail closed", %{scope: scope} do
    body = rich_text("body", %{"of" => ["section"]})
    schema!(scope, %{name: "section", kind: "object", fields: [body]})
    schema!(scope, %{name: "story", fields: [body]})
    source!(scope, "story", %{"body" => [%{"_type" => "section"}]}, %{type: "story"})

    assert {:error, {:unavailable, "story"}} =
             resolve(scope, ref("story", "/body", "node", "story"))
  end

  test "a different project's object definition cannot make an unresolved field public", ctx do
    other = scope!(ctx.workspace, create_project!(ctx.workspace))
    schema!(other, %{name: "profile", kind: "object", fields: []})
    field = %{"name" => "bio", "type" => "profile"}

    schema!(ctx.scope, %{
      name: "author",
      fields: [%{"name" => "details", "type" => "object", "fields" => [field]}]
    })

    content = %{"details" => %{"bio" => %{"name" => "Ada", "pin" => "hidden"}}}
    source!(ctx.scope, "author", content, %{type: "author"})
    name = ref("author", "/details/bio/name", "node", "author")
    assert {:error, {:unavailable, "author"}} = resolve(ctx.scope, name)

    pin = %{"name" => "pin", "type" => "string", "hidden" => true}
    schema!(ctx.scope, %{name: "profile", kind: "object", fields: [pin]})
    assert {:ok, %{values: %{"node" => "Ada"}}} = resolve(ctx.scope, name)

    assert {:error, {:unavailable_field, "author", "/details/bio/pin"}} =
             resolve(ctx.scope, ref("author", "/details/bio/pin", "node", "author"))
  end

  test "field trees deeper than anonymous redaction supports fail closed", %{scope: scope} do
    leaf = %{"name" => "pin", "type" => "string", "hidden" => true}

    {field, value} =
      Enum.reduce(1..34, {leaf, %{"pin" => "hidden"}}, fn _, {child, data} ->
        {%{"name" => "next", "type" => "composite", "fields" => [child]}, %{"next" => data}}
      end)

    schema!(scope, %{name: "deep", fields: [field]})
    source!(scope, "deep", value, %{type: "deep"})
    assert {:error, {:unavailable, "deep"}} = resolve(scope, ref("deep", "/next", "node", "deep"))
  end

  test "hidden fields block direct reads and reads of their enclosing composite", %{scope: scope} do
    hidden = %{"name" => "code", "type" => "string", "hidden" => true}
    details = %{"name" => "details", "type" => "composite", "fields" => [hidden]}
    schema!(scope, %{name: "book", fields: [hidden, details]})
    content = %{"code" => "top", "details" => %{"code" => "nested", "year" => 2026}}
    source!(scope, "book", content, %{type: "book"})

    for path <- ["/code", "/details/code", "/details", ""] do
      assert {:error, {:unavailable_field, "book", ^path}} =
               resolve(scope, ref("book", path, "node", "book"))
    end

    assert {:ok, %{values: %{"node" => 2026}}} =
             resolve(scope, ref("book", "/details/year", "node", "book"))
  end

  test "a hidden Paper heading equal to the slug is still unavailable", %{scope: scope} do
    blocks = %{"name" => "blocks", "type" => "array", "private" => true}
    schema!(scope, %{name: "paper", fields: [blocks]})
    heading = %{"id" => "h", "type" => "heading", "level" => 1, "text" => "article"}
    source!(scope, "article", %{"blocks" => [heading]}, %{type: "paper", title: "article"})

    assert {:error, {:unavailable_field, "article", "/title"}} =
             resolve(scope, ref("article", "/title", "label", "paper"))

    source!(scope, "note", %{"title" => "Authored title"}, %{type: "paper"})

    assert {:ok, %{values: %{"label" => "Authored title"}}} =
             resolve(scope, ref("note", "/title", "label", "paper"))
  end

  test "a public pointer cannot read a title copied from private Paper blocks", %{scope: scope} do
    blocks = %{"name" => "blocks", "type" => "array", "private" => true}
    schema!(scope, %{name: "paper", fields: [blocks]})
    heading = %{"id" => "h", "type" => "heading", "level" => 1, "text" => "Hidden heading"}
    content = %{"blocks" => [heading], "description" => "Open"}
    source!(scope, "article", content, %{type: "paper", title: "Hidden heading"})

    for path <- ["/title", ""] do
      assert {:error, {:unavailable_field, "article", ^path}} =
               resolve(scope, ref("article", path, "label", "paper"))
    end

    assert {:ok, %{values: %{"label" => "Open"}}} =
             resolve(scope, ref("article", "/description", "label", "paper"))
  end

  test "a projected title cannot disclose a private or hidden preview source", %{scope: scope} do
    for {type, restriction, title} <- [
          {"author", %{"visibility" => "private"}, "name"},
          {"editor", %{"hidden" => true}, %{"field" => "name"}},
          {"reader", %{}, "name"}
        ] do
      field = Map.merge(%{"name" => "name", "type" => "string"}, restriction)
      schema!(scope, %{name: type, fields: [field], list_preview: %{"title" => title}})
      source!(scope, type, %{"name" => "Ada"}, %{type: type, title: "Ada"})
      result = resolve(scope, ref(type, "/title", "node", type))

      if type == "reader" do
        assert {:ok, %{values: %{"node" => "Ada"}}} = result
      else
        assert {:error, {:unavailable_field, ^type, "/title"}} = result
      end
    end
  end

  test "workspace-wide schedules also block future publication", %{scope: scope} do
    source!(scope, "future", %{"field" => "hidden"})
    schedule!(%{scope | project_id: nil}, "future", 3600)
    assert {:error, {:unavailable, "future"}} = resolve(scope, ref("future"))
  end

  test "scheduled future publishes fail closed at any depth, not cancelled or past schedules", %{
    scope: scope
  } do
    source!(scope, "parent", %{"field" => ref("future")})
    for id <- ~w(future past cancelled), do: source!(scope, id, %{"field" => id})
    schedule!(scope, "future", 3600)
    schedule!(scope, "past", -3600)
    schedule!(scope, "cancelled", 3600, "cancelled")
    assert {:error, {:unavailable, "future"}} = resolve(scope, ref("parent"))

    assert {:ok, %{values: %{"ref-past" => "past", "ref-cancelled" => "cancelled"}}} =
             resolve(scope, [ref("past"), ref("cancelled")])
  end

  test "content embargoes and invalid dates cannot disclose a published value", %{scope: scope} do
    future = DateTime.add(DateTime.utc_now(), 3600) |> DateTime.to_iso8601()

    for {id, value} <- [
          {"embargo_until", future},
          {"publishAt", future},
          {"publish_at", "bad"},
          {"private", true},
          {"deleted", true},
          {"visibility", "private"}
        ] do
      source!(scope, id, %{"field" => "hidden", id => value})
      assert {:error, {:unavailable, ^id}} = resolve(scope, ref(id))
    end

    source!(scope, "released", %{"field" => 5, "embargo_until" => "2020-01-01T01:00:00+01:00"})
    assert {:ok, %{values: %{"ref-released" => 5}}} = resolve(scope, ref("released"))
  end
end
