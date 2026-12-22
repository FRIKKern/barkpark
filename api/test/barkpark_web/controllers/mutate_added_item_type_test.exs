defmodule BarkparkWeb.MutateAddedItemTypeTest do
  @moduledoc """
  task-b20940a795db36b2: GROQ adds `_type` to an array item that stores none.
  A client that reads a page, changes one paragraph and saves the whole array
  sends those types back. They are not stored: `Content.Mutations.AddedItemTypes`
  drops one only on a block it can identify, and stores anything else as sent.
  """
  use BarkparkWeb.ConnCase, async: false

  # @impacted-by lib/barkpark/content/item_types.ex
  # @impacted-by lib/barkpark/content/mutations/added_item_types.ex

  alias Barkpark.{Auth, Content, QueryCounter, Tenancy}
  alias Barkpark.Content.CallerContext
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  @dataset "production"

  setup do
    suffix = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "ait-ws-#{suffix}", name: "Item types"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "default", name: "Default"})
    scope = [workspace_id: ws.id, project_id: proj.id]
    schema!(scope, "section")

    raw = "ait-#{suffix}"
    {:ok, token} = Auth.create_token(raw, "ait", @dataset, ~w(read write publish))
    {:ok, _} = TenancyAuth.create_membership(ws.id, token.id)

    {:ok, slug: ws.slug, scope: scope, writer: raw}
  end

  defp text(name), do: %{"name" => name, "type" => "string"}

  # A section's type is its member's name. A block's is its `kind`, which the
  # member does not declare; a paragraph has none, so no type is added to it.
  defp schema!(scope, section_name) do
    steps = %{"type" => "composite", "name" => "step", "fields" => [text("id"), text("label")]}

    block = %{
      "type" => "composite",
      "fields" => [
        text("id"),
        text("type"),
        text("text"),
        %{"name" => "steps", "type" => "arrayOf", "of" => steps}
      ]
    }

    section = %{
      "type" => "composite",
      "name" => section_name,
      "fields" => [
        text("id"),
        text("heading"),
        %{"name" => "blocks", "type" => "arrayOf", "of" => block}
      ]
    }

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "page",
          "title" => "Page",
          "visibility" => "public",
          "fields" => [
            text("title"),
            %{"name" => "sections", "type" => "arrayOf", "of" => section}
          ]
        },
        @dataset,
        scope
      )
  end

  defp paragraph(id, text), do: %{"id" => id, "type" => "paragraph", "text" => text}
  defp chart, do: %{"id" => "chart", "type" => "chart", "kind" => "line", "text" => "Sales"}

  defp stage do
    %{
      "id" => "stage",
      "type" => "stage",
      "kind" => "gate",
      "steps" => [%{"id" => "one", "label" => "First"}, %{"id" => "two", "label" => "Second"}]
    }
  end

  defp sections(first \\ "Old") do
    [
      %{
        "id" => "intro",
        "heading" => "Intro",
        "blocks" => [paragraph("p", first), chart(), stage()]
      },
      %{"id" => "end", "heading" => "End", "blocks" => [paragraph("q", "Last")]}
    ]
  end

  defp draft!(ctx, id, sections) do
    attrs = %{"_id" => id, "title" => id, "sections" => sections}
    {:ok, doc} = Content.create_document("page", attrs, @dataset, ctx.scope)
    doc
  end

  defp published!(ctx, id, sections) do
    draft!(ctx, id, sections)
    {:ok, doc} = Content.publish_document(id, "page", @dataset, ctx.scope)
    doc
  end

  defp row(ctx, id) do
    case Content.get_document(id, "page", @dataset, ctx.scope) do
      {:ok, %{doc_id: ^id} = doc} -> doc
      _ -> nil
    end
  end

  defp stored(ctx, id), do: row(ctx, id).content["sections"]

  defp request(ctx) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> ctx.writer)
    |> put_req_header("content-type", "application/json")
  end

  defp groq(ctx, id) do
    request(ctx)
    |> get("/w/#{ctx.slug}/p/default/v2025-02-19/data/query/#{@dataset}", %{
      "query" => ~s|*[_id == "#{id}"][0]|,
      "perspective" => "raw"
    })
    |> json_response(200)
    |> Map.fetch!("result")
  end

  defp mutate(ctx, version, mutation) do
    request(ctx)
    |> post(
      "/w/#{ctx.slug}/p/default/v#{version}/data/mutate/#{@dataset}",
      Jason.encode!(%{"mutations" => [mutation]})
    )
    |> json_response(200)
  end

  defp act(ctx, action) do
    request(ctx)
    |> post(
      "/w/#{ctx.slug}/p/default/v2025-02-19/data/actions/#{@dataset}",
      Jason.encode!(%{"actions" => [action]})
    )
    |> json_response(200)
  end

  # Straight at the mutate batch both routes run.
  defp save(ctx, id, sections, extra \\ []) do
    patch = %{"id" => id, "type" => "page", "set" => %{"sections" => sections}}
    {:ok, _} = Content.apply_mutations([%{"patch" => patch}], @dataset, extra ++ ctx.scope)
    stored(ctx, id)
  end

  defp in_blocks([section | rest], fun), do: [Map.update!(section, "blocks", fun) | rest]

  defp reword(sections, text) do
    in_blocks(sections, fn [first | others] -> [Map.put(first, "text", text) | others] end)
  end

  defp patch_of(read, sections) do
    %{
      "patch" => %{
        "id" => read["_id"],
        "type" => "page",
        "ifRevisionID" => read["_rev"],
        "set" => %{"sections" => sections}
      }
    }
  end

  describe "a page read with GROQ, one paragraph changed, the whole array saved" do
    test "stores the paragraph and no added type, on the first edit of a published page", ctx do
      published!(ctx, "p1", sections())
      read = groq(ctx, "p1")

      # What the read adds: the sections' member name, the blocks' `kind`.
      assert Enum.map(read["sections"], & &1["_type"]) == ["section", "section"]
      [%{"blocks" => blocks} | _] = read["sections"]
      assert Enum.map(blocks, & &1["_type"]) == [nil, "line", "gate"]
      assert Enum.map(List.last(blocks)["steps"], & &1["_type"]) == ["step", "step"]

      body = mutate(ctx, "1", patch_of(read, reword(read["sections"], "New")))

      assert stored(ctx, "drafts.p1") == sections("New")
      assert stored(ctx, "p1") == sections()

      # The response describes the stored document.
      assert [%{"document" => %{"sections" => answered}}] = body["results"]
      assert answered == sections("New")
    end

    test "two saves in a row and a publish keep it that way; reads still answer the type", ctx do
      published!(ctx, "p1", sections())
      read = groq(ctx, "p1")
      mutate(ctx, "1", patch_of(read, reword(read["sections"], "One")))

      read = groq(ctx, "drafts.p1")
      assert [_, %{"_type" => "line"}, %{"_type" => "gate"}] = hd(read["sections"])["blocks"]
      mutate(ctx, "1", patch_of(read, reword(read["sections"], "Two")))
      assert stored(ctx, "drafts.p1") == sections("Two")

      {:ok, _} = Content.publish_document("p1", "page", @dataset, ctx.scope)
      assert stored(ctx, "p1") == sections("Two")
      assert [_, %{"_type" => "line"}, _] = hd(groq(ctx, "p1")["sections"])["blocks"]
    end

    test "on Sanity's route, a patch of the published id and of the draft", ctx do
      published!(ctx, "p1", sections())
      read = groq(ctx, "p1")
      mutate(ctx, "2025-02-19", patch_of(read, reword(read["sections"], "Live")))
      assert stored(ctx, "p1") == sections("Live")
      refute row(ctx, "drafts.p1")

      draft!(ctx, "p2", sections())
      read = groq(ctx, "drafts.p2")
      mutate(ctx, "2025-02-19", patch_of(read, reword(read["sections"], "Draft")))
      assert stored(ctx, "drafts.p2") == sections("Draft")
    end

    test "createOrReplace of the whole document, with and without a draft", ctx do
      published!(ctx, "p1", sections())
      doc = Map.update!(groq(ctx, "p1"), "sections", &reword(&1, "One"))
      mutate(ctx, "1", %{"createOrReplace" => doc})
      assert stored(ctx, "drafts.p1") == sections("One")

      doc = Map.update!(groq(ctx, "drafts.p1"), "sections", &reword(&1, "Two"))
      mutate(ctx, "1", %{"createOrReplace" => doc})
      assert stored(ctx, "drafts.p1") == sections("Two")

      nested = %{
        "_id" => "p1",
        "_type" => "page",
        "content" => %{"sections" => reword(doc["sections"], "Three")}
      }

      mutate(ctx, "1", %{"replace" => nested})
      assert stored(ctx, "drafts.p1") == sections("Three")
    end

    test "createOrReplace on Sanity's route replaces the published document", ctx do
      published!(ctx, "p1", sections())
      doc = Map.update!(groq(ctx, "p1"), "sections", &reword(&1, "Live"))
      mutate(ctx, "2025-02-19", %{"createOrReplace" => doc})
      assert stored(ctx, "p1") == sections("Live")
    end

    test "Sanity actions edit and replaceDraft", ctx do
      published!(ctx, "p1", sections())
      read = groq(ctx, "p1")

      act(ctx, %{
        "actionType" => "sanity.action.document.edit",
        "publishedId" => "p1",
        "draftId" => "drafts.p1",
        "patch" => %{"set" => %{"sections" => reword(read["sections"], "Edit")}}
      })

      assert stored(ctx, "drafts.p1") == sections("Edit")

      attributes =
        ctx
        |> groq("drafts.p1")
        |> Map.update!("sections", &reword(&1, "Replaced"))

      act(ctx, %{
        "actionType" => "sanity.action.document.replaceDraft",
        "publishedId" => "p1",
        "attributes" => attributes
      })

      assert stored(ctx, "drafts.p1") == sections("Replaced")
    end

    test "an array set through a path", ctx do
      draft!(ctx, "p1", sections())
      [first | _] = reword(groq(ctx, "drafts.p1")["sections"], "New")

      patch = %{
        "id" => "p1",
        "type" => "page",
        "set" => %{"sections[0].blocks" => first["blocks"]}
      }

      mutate(ctx, "1", %{"patch" => patch})
      assert stored(ctx, "drafts.p1") == sections("New")
    end
  end

  describe "which block is the same block" do
    setup ctx do
      draft!(ctx, "p1", sections())
      {:ok, read: groq(ctx, "drafts.p1")["sections"]}
    end

    test "blocks and sections moved within their own list", %{read: read} = ctx do
      moved = read |> in_blocks(&Enum.reverse/1) |> Enum.reverse()
      expected = sections() |> in_blocks(&Enum.reverse/1) |> Enum.reverse()
      assert save(ctx, "drafts.p1", moved) == expected
    end

    test "a copy with a new id is a new block, stored as sent", %{read: read} = ctx do
      copy = fn [p, chart, stage] -> [p, chart, Map.put(chart, "id", "copy"), stage] end
      [_, _, copied, _] = hd(save(ctx, "drafts.p1", in_blocks(read, copy)))["blocks"]
      assert copied == Map.merge(chart(), %{"id" => "copy", "_type" => "line"})

      assert hd(stored(ctx, "drafts.p1"))["blocks"] ==
               List.insert_at(hd(sections())["blocks"], 2, copied)
    end

    test "two blocks with one id are stored as sent", %{read: read} = ctx do
      twice = fn [p, chart, stage] -> [p, chart, chart, stage] end
      typed = Map.put(chart(), "_type", "line")

      assert hd(save(ctx, "drafts.p1", in_blocks(read, twice)))["blocks"] ==
               [paragraph("p", "Old"), typed, typed, stage()]

      # The stored ids are now the duplicates: still no telling which is which.
      draft!(ctx, "p2", in_blocks(sections(), fn _ -> [chart(), chart()] end))
      one = in_blocks(groq(ctx, "drafts.p2")["sections"], &Enum.take(&1, 1))
      assert hd(save(ctx, "drafts.p2", one))["blocks"] == [typed]
    end

    test "a block moved to another list is stored as sent", %{read: read} = ctx do
      [%{"blocks" => [p, chart, stage]} = intro, last] = read
      moved = [%{intro | "blocks" => [p, stage]}, Map.update!(last, "blocks", &(&1 ++ [chart]))]

      assert [%{"blocks" => first}, %{"blocks" => second}] = save(ctx, "drafts.p1", moved)
      assert first == [paragraph("p", "Old"), stage()]
      assert second == [paragraph("q", "Last"), Map.put(chart(), "_type", "line")]
    end

    test "a block with no id is stored as sent, and so is all inside it", ctx do
      bare = Enum.map(sections(), &Map.delete(&1, "id"))
      draft!(ctx, "p2", bare)
      read = groq(ctx, "drafts.p2")["sections"]
      assert save(ctx, "drafts.p2", read) == read
    end

    test "a `_key` names the block before its `id` does", ctx do
      keyed = fn key, block -> Map.merge(block, %{"_key" => key, "id" => "same"}) end
      blocks = [keyed.("a", chart()), keyed.("b", stage())]
      stored = in_blocks(sections(), fn _ -> blocks end)
      draft!(ctx, "p2", stored)
      read = groq(ctx, "drafts.p2")["sections"]

      assert save(ctx, "drafts.p2", in_blocks(read, &Enum.reverse/1)) ==
               in_blocks(stored, &Enum.reverse/1)

      # One block's `_key` with another's `id` is neither, with or without an
      # `id` of its own on the first.
      mixed = Map.merge(chart(), %{"_key" => "a", "id" => "stage", "_type" => "line"})
      first = Map.put(chart(), "_key", "a")

      for {id, first} <- [{"p3", first}, {"p4", Map.delete(first, "id")}] do
        draft!(ctx, id, in_blocks(sections(), fn _ -> [first, stage()] end))
        sent = in_blocks(sections(), fn _ -> [mixed] end)
        assert hd(save(ctx, "drafts." <> id, sent))["blocks"] == [mixed]
      end
    end
  end

  describe "which value was added" do
    setup ctx do
      draft!(ctx, "p1", sections())
      {:ok, read: groq(ctx, "drafts.p1")["sections"]}
    end

    test "a `_type` with another value is stored", %{read: read} = ctx do
      retype = fn [p, chart, stage] -> [p, Map.put(chart, "_type", "custom"), stage] end
      [_, saved, _] = hd(save(ctx, "drafts.p1", in_blocks(read, retype)))["blocks"]
      assert saved == Map.put(chart(), "_type", "custom")
    end

    test "a new block keeps the `_type` it was sent with", %{read: read} = ctx do
      new = %{"id" => "new", "type" => "chart", "kind" => "bar", "_type" => "bar"}
      saved = save(ctx, "drafts.p1", in_blocks(read, &(&1 ++ [new])))
      assert saved == in_blocks(sections(), &(&1 ++ [new]))
    end

    test "a page that stores `_type` on every item keeps every one", ctx do
      steps = Enum.map(stage()["steps"], &Map.put(&1, "_type", "step"))
      chart = Map.put(chart(), "_type", "line")
      stage = Map.merge(stage(), %{"_type" => "gate", "steps" => steps})

      from_sanity =
        sections()
        |> in_blocks(fn [p, _, _] -> [Map.put(p, "_type", "paragraph"), chart, stage] end)
        |> Enum.map(&Map.put(&1, "_type", "section"))

      draft!(ctx, "p2", from_sanity)
      read = groq(ctx, "drafts.p2")["sections"]
      assert save(ctx, "drafts.p2", reword(read, "New")) == reword(from_sanity, "New")
    end

    test "a changed `kind` is the type the next read answers", %{read: read} = ctx do
      rekind = fn [p, chart, stage] -> [p, Map.put(chart, "kind", "bar"), stage] end
      [_, saved, _] = hd(save(ctx, "drafts.p1", in_blocks(read, rekind)))["blocks"]
      assert saved == Map.put(chart(), "kind", "bar")

      # Without its `kind`, the sent `_type` is all that names the block.
      unkind = fn [p, chart, stage] -> [p, Map.delete(chart, "kind"), stage] end
      draft!(ctx, "p2", sections())
      [_, saved, _] = hd(save(ctx, "drafts.p2", in_blocks(read, unkind)))["blocks"]
      assert saved == chart() |> Map.delete("kind") |> Map.put("_type", "line")
    end

    test "a type the schema no longer adds is stored as sent", %{read: read} = ctx do
      schema!(ctx.scope, "part")
      saved = save(ctx, "drafts.p1", read)
      assert Enum.map(saved, & &1["_type"]) == ["section", "section"]
      assert hd(saved)["blocks"] == hd(sections())["blocks"]
    end

    test "a hidden marker decides nothing for a writer who cannot read it", ctx do
      part = %{
        "type" => "composite",
        "name" => "part",
        "options" => %{"typeField" => "shape"},
        "fields" => [text("id"), Map.put(text("shape"), "private", true)]
      }

      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => "page",
            "title" => "Page",
            "visibility" => "public",
            "fields" => [
              text("title"),
              %{"name" => "sections", "type" => "arrayOf", "of" => part}
            ]
          },
          @dataset,
          ctx.scope
        )

      stored = [%{"id" => "a", "shape" => "round"}]
      sent = fn type -> [%{"id" => "a", "_type" => type}] end
      member = [caller_context: %CallerContext{}]
      admin = [caller_context: %CallerContext{is_admin: true}]

      # The member reads the member's name, never the hidden value.
      draft!(ctx, "p2", stored)
      assert save(ctx, "drafts.p2", sent.("part"), member) == [%{"id" => "a"}]

      draft!(ctx, "p3", stored)
      assert save(ctx, "drafts.p3", sent.("round"), member) == sent.("round")

      draft!(ctx, "p4", stored)
      typed = Enum.map(stored, &Map.put(&1, "_type", "round"))
      assert save(ctx, "drafts.p4", typed, admin) == stored
    end
  end

  describe "writes that store what they were sent" do
    test "create, createIfNotExists, a restore and replication", ctx do
      draft!(ctx, "p1", sections())
      read = groq(ctx, "drafts.p1")["sections"]
      doc = fn id -> %{"_id" => id, "_type" => "page", "title" => id, "sections" => read} end

      apply! = fn mutation, extra ->
        {:ok, _} = Content.apply_mutations([mutation], @dataset, extra ++ ctx.scope)
      end

      apply!.(%{"createIfNotExists" => doc.("p1")}, [])
      assert stored(ctx, "drafts.p1") == sections()

      apply!.(%{"create" => doc.("p2")}, [])
      apply!.(%{"createIfNotExists" => doc.("p3")}, [])
      apply!.(%{"createOrReplace" => doc.("p4")}, [])
      for id <- ~w(p2 p3 p4), do: assert(stored(ctx, "drafts." <> id) == read)

      apply!.(%{"createOrReplace" => doc.("p1")}, restore: true)
      assert stored(ctx, "drafts.p1") == read

      draft!(ctx, "p5", sections())
      assert save(ctx, "drafts.p5", read, source: :sync) == read
    end
  end

  test "dropping the added types costs no query", ctx do
    for id <- ~w(p1 p2), do: draft!(ctx, id, sections())
    read = groq(ctx, "drafts.p1")["sections"]
    warm = save(ctx, "drafts.p2", sections("Warm"))
    assert warm == sections("Warm")

    {plain, without} = QueryCounter.count(fn -> save(ctx, "drafts.p2", sections("New")) end)

    {typed, with_types} =
      QueryCounter.count(fn -> save(ctx, "drafts.p1", reword(read, "New")) end)

    assert plain == typed
    assert with_types == without
  end
end
