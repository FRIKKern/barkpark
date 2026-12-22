defmodule BarkparkWeb.MutateGuardNotStoredTest do
  @moduledoc """
  task-6d627ae2752ff188: `ifRevisionID` and `ifMatch` guard a whole-document
  write and are not part of the document. They used to be stored as fields, so
  a document read and sent back whole was refused by its own old revision.
  Beside the fields they always guard; under `content` and in a patch's `set`
  they are the caller's own fields.
  """
  use BarkparkWeb.ConnCase, async: false

  # @impacted-by lib/barkpark/content/writer.ex
  # @impacted-by lib/barkpark/sync/document_body.ex

  alias Barkpark.{Auth, Content, Repo, Tenancy}
  alias Barkpark.Content.Envelope
  alias Barkpark.Sync
  alias Barkpark.Sync.Pusher
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  @dataset "production"
  @names ~w(ifRevisionID ifMatch)
  @server_keys ~w(_rev _draft _publishedId _createdAt _updatedAt)

  setup do
    {ws, scope} = workspace!()
    raw = "gns-#{System.unique_integer([:positive])}"
    {:ok, token} = Auth.create_token(raw, "gns", @dataset, ~w(read write publish))
    {:ok, _} = TenancyAuth.create_membership(ws.id, token.id)

    {:ok, c: %{slug: ws.slug, scope: scope, token: raw}}
  end

  defp workspace! do
    slug = "gns-ws-#{System.unique_integer([:positive])}"
    {:ok, ws} = Tenancy.create_workspace(%{slug: slug, name: "Guards"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "default", name: "Default"})
    scope = [workspace_id: ws.id, project_id: proj.id]
    schema!(scope, "note", [])
    schema!(scope, "both", @names)
    {ws, scope}
  end

  defp schema!(scope, name, declared) do
    fields = for n <- ["title", "words" | declared], do: %{"name" => n, "type" => "string"}

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => name, "title" => name, "visibility" => "public", "fields" => fields},
        @dataset,
        scope
      )
  end

  defp conn(c), do: put_req_header(scoped_conn(), "authorization", "Bearer " <> c.token)

  defp send_to(c, mutations, opts \\ []) do
    conn = put_req_header(conn(c), "content-type", "application/json")
    conn = if rev = opts[:if_match], do: put_req_header(conn, "if-match", rev), else: conn
    path = "/w/#{c.slug}/p/default/v#{opts[:version] || "1"}/data/mutate/#{@dataset}"
    body = Map.merge(%{"mutations" => List.wrap(mutations)}, opts[:body] || %{})
    post(conn, path, Jason.encode!(body))
  end

  defp ok!(resp) do
    assert resp.status == 200, resp.resp_body
    resp
  end

  defp read(c, id, type \\ "note") do
    body =
      conn(c)
      |> get("/w/#{c.slug}/p/default/v1/data/doc/#{@dataset}/#{type}/#{id}")
      |> json_response(200)

    body["result"] || body["document"] || body
  end

  defp row(c, id, type \\ "note") do
    case Content.get_document(id, type, @dataset, c.scope) do
      {:ok, %{doc_id: ^id} = doc} -> doc
      _ -> nil
    end
  end

  defp doc(id, words, more \\ %{}),
    do: Map.merge(%{"_id" => id, "_type" => "note", "title" => "T", "words" => words}, more)

  defp draft!(c, id, more \\ %{}) do
    ok!(send_to(c, %{"createOrReplace" => doc(id, "old", more)}))
    row(c, "drafts." <> id, more["_type"] || "note")
  end

  defp live!(c, id) do
    ok!(send_to(c, %{"create" => doc(id, "old")}, version: "2025-02-19"))
    row(c, id)
  end

  # A document from a server that stored the guards.
  defp with_leftover(doc) do
    content = Map.merge(doc.content, %{"ifRevisionID" => "old-rev", "ifMatch" => "old-rev"})
    doc |> Ecto.Changeset.change(content: content) |> Repo.update!()
  end

  # A document of a type that declares both names, with a value in each.
  @own %{"words" => "old", "ifRevisionID" => "mine", "ifMatch" => "too"}
  defp both!(c, id) do
    body = %{"_id" => id, "_type" => "both", "title" => "T", "content" => @own}
    ok!(send_to(c, %{"createOrReplace" => body}))
    row(c, "drafts." <> id, "both")
  end

  defp as_read(doc, words), do: doc |> Map.drop(@server_keys) |> Map.put("words", words)

  defp assert_written(doc, words) do
    assert doc.content["words"] == words
    assert Map.take(doc.content, @names) == %{}
  end

  defp assert_untouched(c, before, resp) do
    assert resp.status == 412, resp.resp_body
    now = row(c, before.doc_id, before.type)
    assert {now.rev, now.content} == {before.rev, before.content}
  end

  describe "a guard is not stored" do
    for verb <- ["createOrReplace", "replace"], name <- @names do
      test "#{verb} with #{name}", %{c: c} do
        old = draft!(c, "a")
        ok!(send_to(c, %{unquote(verb) => doc("a", "new", %{unquote(name) => old.rev})}))
        assert_written(row(c, "drafts.a"), "new")
      end
    end

    test "the If-Match header, on createOrReplace and replace", %{c: c} do
      for verb <- ["createOrReplace", "replace"] do
        old = draft!(c, verb)
        ok!(send_to(c, %{verb => doc(verb, "new")}, if_match: ~s("#{old.rev}")))
        assert_written(row(c, "drafts." <> verb), "new")
      end
    end

    test "create and createIfNotExists of a new document", %{c: c} do
      for verb <- ["create", "createIfNotExists"] do
        ok!(send_to(c, %{verb => doc(verb, "new", %{"ifRevisionID" => "any"})}))
        assert_written(row(c, "drafts." <> verb), "new")
      end
    end

    test "each document in a batch", %{c: c} do
      a = draft!(c, "a")
      b = draft!(c, "b")

      ok!(
        send_to(c, [
          %{"createOrReplace" => doc("a", "new", %{"ifRevisionID" => a.rev})},
          %{"replace" => doc("b", "new", %{"ifMatch" => b.rev})}
        ])
      )

      assert_written(row(c, "drafts.a"), "new")
      assert_written(row(c, "drafts.b"), "new")
    end

    test "publish: true, by body and by header", %{c: c} do
      old = live!(c, "a")
      body = doc("a", "new", %{"ifRevisionID" => old.rev})
      ok!(send_to(c, %{"createOrReplace" => body, "publish" => true}))
      assert_written(row(c, "a"), "new")

      header = %{"createOrReplace" => doc("a", "newer"), "publish" => true}
      ok!(send_to(c, header, if_match: row(c, "a").rev))
      assert_written(row(c, "a"), "newer")
    end

    test "the dated route, by body and by header", %{c: c} do
      old = live!(c, "a")
      body = %{"createOrReplace" => doc("a", "new", %{"ifRevisionID" => old.rev})}
      ok!(send_to(c, body, version: "2025-02-19"))
      assert_written(row(c, "a"), "new")

      header = [version: "2025-02-19", if_match: row(c, "a").rev]
      ok!(send_to(c, %{"createOrReplace" => doc("a", "newer")}, header))
      assert_written(row(c, "a"), "newer")
    end

    test "a script can guard, read and write the document again", %{c: c} do
      draft!(c, "a")

      for words <- ["one", "two", "three"] do
        read = read(c, "drafts.a")
        body = read |> as_read(words) |> Map.put("ifRevisionID", read["_rev"])
        ok!(send_to(c, %{"createOrReplace" => body}))
      end

      ok!(send_to(c, %{"createOrReplace" => as_read(read(c, "drafts.a"), "four")}))
      assert_written(row(c, "drafts.a"), "four")
    end
  end

  describe "a wrong revision is refused and changes nothing" do
    test "in the body and in the header", %{c: c} do
      old = draft!(c, "a")

      for verb <- ["createOrReplace", "replace", "create", "createIfNotExists"] do
        for name <- @names do
          assert_untouched(c, old, send_to(c, %{verb => doc("a", "new", %{name => "wrong"})}))
        end

        assert_untouched(c, old, send_to(c, %{verb => doc("a", "new")}, if_match: "wrong"))
      end
    end

    test "in a batch, which is refused whole", %{c: c} do
      a = draft!(c, "a")
      b = draft!(c, "b")

      resp =
        send_to(c, [
          %{"createOrReplace" => doc("a", "new", %{"ifRevisionID" => a.rev})},
          %{"createOrReplace" => doc("b", "new", %{"ifRevisionID" => "wrong"})}
        ])

      assert_untouched(c, a, resp)
      assert_untouched(c, b, resp)
    end

    test "with publish: true and on the dated route", %{c: c} do
      old = live!(c, "a")
      stale = doc("a", "new", %{"ifRevisionID" => "wrong"})
      whole = %{"createOrReplace" => doc("a", "new")}
      direct = Map.put(whole, "publish", true)
      dated = [version: "2025-02-19"]

      assert_untouched(c, old, send_to(c, %{"createOrReplace" => stale, "publish" => true}))
      assert_untouched(c, old, send_to(c, direct, if_match: "wrong"))
      assert_untouched(c, old, send_to(c, %{"createOrReplace" => stale}, dated))
      assert_untouched(c, old, send_to(c, whole, [if_match: "wrong"] ++ dated))
    end

    test "on a document that is not there", %{c: c} do
      resp = send_to(c, %{"createOrReplace" => doc("gone", "new", %{"ifRevisionID" => "r"})})
      assert resp.status == 412
      assert send_to(c, %{"createOrReplace" => doc("gone", "new")}, if_match: "r").status == 412
      refute row(c, "drafts.gone")
    end

    test "with restore: true", %{c: c} do
      old = draft!(c, "a")
      restore = [body: %{"restore" => true}]

      for name <- @names do
        body = %{"createOrReplace" => doc("a", "new", %{name => "wrong"})}
        assert_untouched(c, old, send_to(c, body, restore))
      end

      body = %{"createOrReplace" => doc("a", "new")}
      assert_untouched(c, old, send_to(c, body, [if_match: "wrong"] ++ restore))

      ok!(send_to(c, %{"createOrReplace" => doc("a", "new", %{"ifMatch" => old.rev})}, restore))
      assert_written(row(c, "drafts.a"), "new")
    end

    test "on a type that declares fields with the names", %{c: c} do
      old = both!(c, "a")

      for name <- @names do
        body = doc("a", "new", %{"_type" => "both", name => "wrong"})
        assert_untouched(c, old, send_to(c, %{"createOrReplace" => body}))
      end

      body = doc("a", "new", %{"_type" => "both", "ifRevisionID" => old.rev})
      ok!(send_to(c, %{"createOrReplace" => body}))
      assert_written(row(c, "drafts.a", "both"), "new")
    end

    test "outside a content map", %{c: c} do
      old = both!(c, "a")
      body = %{"_id" => "a", "_type" => "both", "title" => "T", "content" => @own}

      for name <- @names do
        stale = %{"createOrReplace" => Map.put(body, name, "wrong")}
        assert_untouched(c, old, send_to(c, stale))
      end
    end
  end

  describe "the caller's own fields with the names are kept" do
    test "under content, on any type, with and without a guard", %{c: c} do
      for type <- ["note", "both"] do
        body = %{"_id" => type, "_type" => type, "title" => "T", "content" => @own}
        ok!(send_to(c, %{"createOrReplace" => body}))
        first = row(c, "drafts." <> type, type)
        assert Map.take(first.content, Map.keys(@own)) == @own

        fields = %{@own | "words" => "new"}
        next = %{body | "content" => fields} |> Map.put("ifRevisionID", first.rev)
        ok!(send_to(c, %{"createOrReplace" => next}))
        assert Map.take(row(c, "drafts." <> type, type).content, Map.keys(@own)) == fields

        header = [if_match: row(c, "drafts." <> type, type).rev]
        ok!(send_to(c, %{"replace" => body}, header))
        assert Map.take(row(c, "drafts." <> type, type).content, Map.keys(@own)) == @own
      end
    end

    test "in a patch's set, and they are read as stored", %{c: c} do
      old = draft!(c, "a")
      patch = %{"id" => "a", "type" => "note", "ifRevisionID" => old.rev, "set" => @own}
      ok!(send_to(c, %{"patch" => patch}))
      assert Map.take(row(c, "drafts.a").content, Map.keys(@own)) == @own
      assert Map.take(read(c, "drafts.a"), Map.keys(@own)) == @own
    end
  end

  describe "a document that holds the names from before" do
    test "is refused as read until a patch unsets them", %{c: c} do
      old = c |> draft!("a") |> with_leftover()
      body = %{"createOrReplace" => as_read(read(c, "drafts.a"), "new")}
      assert_untouched(c, old, send_to(c, body))

      ok!(send_to(c, %{"patch" => %{"id" => "a", "type" => "note", "unset" => @names}}))
      ok!(send_to(c, %{"createOrReplace" => as_read(read(c, "drafts.a"), "new")}))
      assert_written(row(c, "drafts.a"), "new")
    end
  end

  describe "server sync" do
    defp sync_push(c, doc, base_rev) do
      pushed = Pusher.payload_mutations(doc, doc["_type"], base_rev)
      Content.apply_mutations(pushed, @dataset, [source: :api] ++ c.scope)
    end

    test "pushes a guarded write and stores no guard", %{c: c} do
      old = draft!(c, "a")
      assert {:error, {:rev_mismatch, _}} = sync_push(c, doc("a", "new"), "wrong")
      assert row(c, "drafts.a").rev == old.rev
      assert {:ok, _} = sync_push(c, doc("a", "new"), old.rev)
      assert_written(row(c, "drafts.a"), "new")
    end

    test "pushes updates of a type that declares both names", %{c: c} do
      fields = Map.merge(@own, %{"_type" => "both", "words" => "new"})
      assert {:ok, _} = sync_push(c, doc("a", "old", fields), nil)
      old = row(c, "drafts.a", "both")

      newer = %{fields | "words" => "newer"}
      assert {:error, {:rev_mismatch, _}} = sync_push(c, doc("a", "old", newer), "wrong")
      assert row(c, "drafts.a", "both").rev == old.rev
      assert {:ok, _} = sync_push(c, doc("a", "old", newer), old.rev)

      assert Map.take(row(c, "drafts.a", "both").content, Map.keys(@own)) ==
               %{@own | "words" => "newer"}
    end

    test "pulls a document that has fields with the names", %{c: c} do
      ctx = %{source: "gns-#{c.slug}", dataset: @dataset, scope: c.scope}

      for {type, id} <- [{"note", 1}, {"both", 2}] do
        remote = doc(type, "old", Map.merge(@own, %{"_type" => type, "_rev" => "r1"}))
        data = Jason.encode!(%{"result" => remote, "type" => type})
        frame = "id: #{id}\nevent: mutation\ndata: #{data}\n\n"

        assert {[{^id, {:ok, :applied}}], _} = Sync.apply_frames(frame, ctx)
        assert Map.take(row(c, "drafts." <> type, type).content, Map.keys(@own)) == @own
      end
    end

    test "a published document is the same after a push and a pull", %{c: c} do
      for {id, fields} <- [
            {"own", Map.merge(@own, %{"content" => %{"a" => 1}, "status" => "review"})},
            {"columns", %{"content" => %{"a" => 1}, "status" => "review"}}
          ] do
        attrs = %{"_id" => id, "title" => "T", "content" => fields}
        {:ok, _} = Content.create_document("both", attrs, @dataset, c.scope)
        {:ok, here} = Content.publish_document(id, "both", @dataset, c.scope)

        {_, there} = workspace!()
        there = %{scope: there}
        assert {:ok, _} = sync_push(there, Envelope.render(here, nil, :internal), nil)
        pushed = row(there, id, "both")
        assert {pushed.title, Map.take(pushed.content, Map.keys(fields))} == {"T", fields}

        # Only a document with a guard's name is nested on the way in.
        if id == "own" do
          {ws, back} = workspace!()
          back = %{scope: back}
          ctx = %{source: "gns-#{ws.slug}", dataset: @dataset, scope: back.scope}
          result = Envelope.render(pushed, nil, :internal)
          data = Jason.encode!(%{"result" => result, "type" => "both"})
          frame = "id: 1\nevent: mutation\ndata: #{data}\n\n"

          assert {[{1, {:ok, :applied}}], _} = Sync.apply_frames(frame, ctx)
          pulled = row(back, id, "both")
          assert {pulled.title, Map.take(pulled.content, Map.keys(fields))} == {"T", fields}
        end
      end
    end
  end
end
