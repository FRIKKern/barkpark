defmodule BarkparkWeb.MutateGuardNotStoredTest do
  @moduledoc """
  task-6d627ae2752ff188: `ifRevisionID` and `ifMatch` guard a whole-document
  write and are not part of the document. They used to be stored as fields, so
  a document read and sent back whole was refused by its own old revision.
  """
  use BarkparkWeb.ConnCase, async: false

  # @impacted-by lib/barkpark/content/write_guard.ex

  alias Barkpark.{Auth, Content, Repo, Tenancy}
  alias Barkpark.Content.{CallerContext, Envelope}
  alias Barkpark.Sync.Pusher
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  @dataset "production"
  @names ~w(ifRevisionID ifMatch)
  @server_keys ~w(_rev _draft _publishedId _createdAt _updatedAt)

  setup do
    suffix = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "gns-ws-#{suffix}", name: "Guards"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "default", name: "Default"})
    scope = [workspace_id: ws.id, project_id: proj.id]

    schema!(scope, "note", [])
    schema!(scope, "one", ["ifRevisionID"])
    schema!(scope, "both", @names)

    raw = "gns-#{suffix}"
    {:ok, token} = Auth.create_token(raw, "gns", @dataset, ~w(read write publish))
    {:ok, _} = TenancyAuth.create_membership(ws.id, token.id)

    {:ok, c: %{slug: ws.slug, scope: scope, token: raw}}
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

  defp export(c, id) do
    resp = get(conn(c), "/w/#{c.slug}/p/default/v1/data/export/#{@dataset}?perspective=raw")
    assert resp.status == 200

    resp.resp_body
    |> String.split("\n", trim: true)
    |> Enum.map(&Jason.decode!/1)
    |> Enum.find(&(&1["_id"] == id))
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

    test "what server sync pushes", %{c: c} do
      old = draft!(c, "a")
      pushed = Pusher.payload_mutations(doc("a", "new"), "note", old.rev)
      {:ok, _} = Content.apply_mutations(pushed, @dataset, [source: :api] ++ c.scope)
      assert_written(row(c, "drafts.a"), "new")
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
  end

  describe "a document that holds the names from before" do
    test "is read and exported without them, and is not changed by that", %{c: c} do
      old = c |> draft!("a") |> with_leftover()

      assert Map.take(read(c, "drafts.a"), @names) == %{}
      assert Map.take(export(c, "drafts.a"), @names) == %{}

      snapshot = Map.take(old, ~w(doc_id type content dataset workspace_id project_id)a)

      for caller <- [CallerContext.anonymous(), %CallerContext{is_admin: true}] do
        assert Map.take(Envelope.redact_snapshot(snapshot, nil, caller), @names) == %{}
      end

      now = row(c, "drafts.a")
      assert {now.rev, now.content} == {old.rev, old.content}
    end

    test "is written back as read, with and without a guard, and loses them", %{c: c} do
      for {id, guard} <- [{"plain", false}, {"guarded", true}] do
        old = c |> draft!(id) |> with_leftover()
        body = %{"createOrReplace" => as_read(read(c, old.doc_id), "new")}
        ok!(send_to(c, body, if_match: guard && old.rev))
        assert_written(row(c, old.doc_id), "new")
      end
    end

    test "is still guarded", %{c: c} do
      old = c |> draft!("a") |> with_leftover()
      body = %{"createOrReplace" => as_read(read(c, "drafts.a"), "new")}
      assert_untouched(c, old, send_to(c, body, if_match: "wrong"))
    end

    test "loses them at a patch", %{c: c} do
      c |> draft!("a") |> with_leftover()
      patch = %{"id" => "a", "type" => "note", "set" => %{"words" => "new"}}
      ok!(send_to(c, %{"patch" => patch}))
      assert_written(row(c, "drafts.a"), "new")
    end

    test "is imported from its export, also from a backup made before", %{c: c} do
      c |> draft!("a") |> with_leftover()
      line = as_read(export(c, "drafts.a"), "new")
      before = Map.merge(line, %{"ifRevisionID" => "old-rev", "ifMatch" => "old-rev"})
      restore = [body: %{"restore" => true}]

      ok!(send_to(c, %{"createOrReplace" => %{line | "_id" => "b"}}, restore))
      assert_written(row(c, "drafts.b"), "new")
      ok!(send_to(c, %{"createOrReplace" => %{before | "_id" => "c"}}, restore))
      assert_written(row(c, "drafts.c"), "new")
      ok!(send_to(c, %{"createOrReplace" => before}, restore))
      now = row(c, "drafts.a")
      assert_written(now, "new")

      stale = send_to(c, %{"createOrReplace" => before}, [if_match: "wrong"] ++ restore)
      assert_untouched(c, now, stale)
    end

    test "is mirrored and pushed by server sync", %{c: c} do
      held = doc("a", "new", %{"ifRevisionID" => "old-rev", "ifMatch" => "old-rev"})
      sync = [source: :sync] ++ c.scope
      {:ok, _} = Content.apply_mutations([%{"createOrReplace" => held}], @dataset, sync)
      assert_written(row(c, "drafts.a"), "new")

      assert [%{"create" => created}] = Pusher.payload_mutations(held, "note", nil)
      assert Map.take(created, @names) == %{}
      assert [%{"createOrReplace" => replaced}] = Pusher.payload_mutations(held, "note", "r1")
      assert Map.take(replaced, @names) == %{"ifRevisionID" => "r1"}
    end
  end

  describe "a type that declares a field with the name" do
    test "keeps it as a field, which does not guard", %{c: c} do
      draft!(c, "a", %{"_type" => "one", "ifRevisionID" => "mine"})
      assert row(c, "drafts.a", "one").content["ifRevisionID"] == "mine"

      read = read(c, "drafts.a", "one")
      assert read["ifRevisionID"] == "mine"
      ok!(send_to(c, %{"createOrReplace" => as_read(read, "new")}))

      now = row(c, "drafts.a", "one")

      assert Map.take(now.content, ["words" | @names]) == %{
               "words" => "new",
               "ifRevisionID" => "mine"
             }
    end

    test "is guarded by the other name, the header, or beside content", %{c: c} do
      old = draft!(c, "a", %{"_type" => "one", "ifRevisionID" => "mine"})
      body = doc("a", "new", %{"_type" => "one", "ifRevisionID" => "mine"})
      {fields, keys} = Map.split(body, ["words", "ifRevisionID"])
      nested = Map.merge(keys, %{"content" => fields, "ifRevisionID" => "wrong"})

      other = Map.put(body, "ifMatch", "wrong")
      assert_untouched(c, old, send_to(c, %{"createOrReplace" => other}))
      assert_untouched(c, old, send_to(c, %{"createOrReplace" => body}, if_match: "wrong"))
      assert_untouched(c, old, send_to(c, %{"createOrReplace" => nested}))

      ok!(send_to(c, %{"createOrReplace" => %{nested | "ifRevisionID" => old.rev}}))
      assert row(c, "drafts.a", "one").content["ifRevisionID"] == "mine"
    end

    test "both names declared: the header guards and changes neither field", %{c: c} do
      fields = %{"_type" => "both", "ifRevisionID" => "x", "ifMatch" => "y"}
      old = draft!(c, "a", fields)
      body = %{"createOrReplace" => doc("a", "new", fields)}

      assert_untouched(c, old, send_to(c, body, if_match: "wrong"))
      ok!(send_to(c, body, if_match: old.rev))

      assert Map.take(row(c, "drafts.a", "both").content, @names) ==
               %{"ifRevisionID" => "x", "ifMatch" => "y"}
    end

    test "server sync guards by the name that is free, else only creates" do
      held = doc("a", "new", %{"ifRevisionID" => "x", "ifMatch" => "y"})

      assert [%{"createOrReplace" => one}] =
               Pusher.payload_mutations(held, "one", "r1", ["ifRevisionID"])

      assert Map.take(one, @names) == %{"ifRevisionID" => "x", "ifMatch" => "r1"}
      assert [%{"create" => ^held}] = Pusher.payload_mutations(held, "both", "r1", @names)
    end
  end
end
