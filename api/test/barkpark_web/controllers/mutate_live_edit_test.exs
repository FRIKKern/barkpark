defmodule BarkparkWeb.MutateLiveEditTest do
  @moduledoc """
  gh-27014: a `liveEdit: true` type has no drafts. Every write lands on the
  published document, a publish is a no-op and an unpublish is refused; a type
  without the key keeps its drafts. `Barkpark.Content.LiveEdit`.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.Auth
  alias Barkpark.Content

  setup do
    dataset = "live_#{System.unique_integer([:positive])}"
    token = "barkpark-dev-token-live-#{System.unique_integer([:positive])}"
    ws = Barkpark.Tenancy.get_default_workspace()
    proj = Barkpark.Tenancy.get_default_project()
    Auth.create_token(token, "dev", dataset, ["read", "write", "admin"], ws.id)
    {:ok, _ds} = Barkpark.Tenancy.create_dataset(proj, %{slug: dataset, name: dataset})
    scope = [workspace_id: ws.id, project_id: proj.id]
    type = "innstilling_#{System.unique_integer([:positive])}"
    other = "artikkel_#{System.unique_integer([:positive])}"

    for {name, extra} <- [{type, %{"liveEdit" => true}}, {other, %{}}] do
      {:ok, _} =
        Content.upsert_schema(
          Map.merge(
            %{
              "name" => name,
              "title" => name,
              "fields" => [%{"name" => "body", "type" => "string"}]
            },
            extra
          ),
          dataset,
          scope
        )
    end

    %{
      token: token,
      dataset: dataset,
      scope: scope,
      type: type,
      other: other,
      prefix: "/w/#{ws.slug}/p/#{proj.slug}"
    }
  end

  defp mutate(ctx, mutations, route \\ "/v1/data/mutate/") do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> ctx.token)
    |> put_req_header("content-type", "application/json")
    |> post(route <> ctx.dataset, Jason.encode!(%{"mutations" => mutations}))
  end

  defp doc(ctx, id, body, type \\ nil),
    do: %{"_id" => id, "_type" => type || ctx.type, "title" => id, "content" => %{"body" => body}}

  defp row(ctx, id, type \\ nil) do
    case Content.get_document(id, type || ctx.type, ctx.dataset, ctx.scope) do
      {:ok, %{doc_id: ^id} = d} -> d
      _ -> nil
    end
  end

  defp body(ctx, id), do: row(ctx, id) && row(ctx, id).content["body"]

  defp ok!(resp) do
    assert resp.status == 200, resp.resp_body
    json_response(resp, 200)["results"]
  end

  test "the create family lands on the published id, whatever id it names", ctx do
    [r] = ok!(mutate(ctx, [%{"createOrReplace" => doc(ctx, "drafts.a", "one")}]))
    assert r["id"] == "a"
    assert body(ctx, "a") == "one"
    refute row(ctx, "drafts.a")

    ok!(mutate(ctx, [%{"create" => doc(ctx, "drafts.b", "two")}]))
    assert body(ctx, "b") == "two"
    refute row(ctx, "drafts.b")

    ok!(mutate(ctx, [%{"createIfNotExists" => doc(ctx, "c", "three")}]))
    ok!(mutate(ctx, [%{"createIfNotExists" => doc(ctx, "c", "ignored")}]))
    assert body(ctx, "c") == "three"
    refute row(ctx, "drafts.c")

    # `publish: false` does not make a draft either.
    ok!(mutate(ctx, [%{"createOrReplace" => doc(ctx, "a", "four"), "publish" => false}]))
    assert body(ctx, "a") == "four"
    refute row(ctx, "drafts.a")

    # `create` of an existing document is a conflict, as on the Sanity route.
    assert mutate(ctx, [%{"create" => doc(ctx, "a", "five")}]).status == 409
  end

  test "patch and replace write the published row; the rev is the published row's", ctx do
    ok!(mutate(ctx, [%{"createOrReplace" => doc(ctx, "p", "one")}]))
    rev = row(ctx, "p").rev

    for id <- ["drafts.p", "p"] do
      ok!(
        mutate(ctx, [%{"patch" => %{"id" => id, "type" => ctx.type, "set" => %{"body" => id}}}])
      )

      assert body(ctx, "p") == id
      refute row(ctx, "drafts.p")
    end

    # An untyped patch finds the type from the row.
    ok!(mutate(ctx, [%{"patch" => %{"id" => "p", "set" => %{"body" => "untyped"}}}]))
    assert body(ctx, "p") == "untyped"

    stale = %{"id" => "p", "type" => ctx.type, "ifRevisionID" => rev, "set" => %{"body" => "x"}}
    assert mutate(ctx, [%{"patch" => stale}]).status == 412

    current = %{stale | "ifRevisionID" => row(ctx, "p").rev}
    ok!(mutate(ctx, [%{"patch" => current}]))
    assert body(ctx, "p") == "x"

    ok!(mutate(ctx, [%{"replace" => doc(ctx, "drafts.p", "replaced")}]))
    assert body(ctx, "p") == "replaced"
    refute row(ctx, "drafts.p")

    assert mutate(ctx, [%{"replace" => doc(ctx, "missing", "m")}]).status == 404
    assert mutate(ctx, [%{"patch" => %{"id" => "missing", "type" => ctx.type}}]).status == 404
  end

  test "publish is a no-op, unpublish is refused, delete still deletes", ctx do
    ok!(mutate(ctx, [%{"createOrReplace" => doc(ctx, "d", "one")}]))

    # A client that always publishes after its write keeps working.
    [_, r] =
      ok!(
        mutate(ctx, [
          %{"createOrReplace" => doc(ctx, "d", "two")},
          %{"publish" => %{"id" => "d", "type" => ctx.type}}
        ])
      )

    assert r["operation"] == "noop"
    assert body(ctx, "d") == "two"

    resp = mutate(ctx, [%{"unpublish" => %{"id" => "d", "type" => ctx.type}}])
    assert resp.status == 409
    assert json_response(resp, 409)["error"]["code"] == "halted"
    assert json_response(resp, 409)["error"]["message"] =~ "liveEdit"
    assert body(ctx, "d") == "two"
    refute row(ctx, "drafts.d")

    ok!(mutate(ctx, [%{"delete" => %{"id" => "d", "type" => ctx.type}}]))
    refute row(ctx, "d")
  end

  test "the Sanity-shaped route writes the published id for a drafts. id", ctx do
    route = ctx.prefix <> "/v2025-02-19/data/mutate/"
    ok!(mutate(ctx, [%{"createOrReplace" => doc(ctx, "drafts.s", "one")}], route))
    assert body(ctx, "s") == "one"
    refute row(ctx, "drafts.s")
  end

  test "a draft left from before the type turned live is never written past", ctx do
    {:ok, _} =
      Content.upsert_schema(%{"name" => ctx.type, "liveEdit" => false}, ctx.dataset, ctx.scope)

    ok!(mutate(ctx, [%{"createOrReplace" => doc(ctx, "old", "draft")}]))
    assert row(ctx, "drafts.old")

    {:ok, _} =
      Content.upsert_schema(%{"name" => ctx.type, "liveEdit" => true}, ctx.dataset, ctx.scope)

    resp = mutate(ctx, [%{"createOrReplace" => doc(ctx, "old", "live")}])
    assert resp.status == 409, resp.resp_body
    assert row(ctx, "drafts.old").content["body"] == "draft"

    # Publishing the left-over draft settles it; the next write is live.
    ok!(
      mutate(ctx, [
        %{
          "publish" =>
            BarkparkWeb.PublishReviewTestHelpers.approve_token(
              ctx.token,
              ctx.dataset,
              "old",
              ctx.type
            )
        }
      ])
    )

    assert body(ctx, "old") == "draft"
    ok!(mutate(ctx, [%{"createOrReplace" => doc(ctx, "old", "live")}]))
    assert body(ctx, "old") == "live"
  end

  test "a type without liveEdit keeps its drafts", ctx do
    ok!(mutate(ctx, [%{"createOrReplace" => doc(ctx, "n", "one", ctx.other)}]))
    assert row(ctx, "drafts.n", ctx.other)
    refute row(ctx, "n", ctx.other)

    assert mutate(ctx, [%{"publish" => %{"id" => "missing", "type" => ctx.other}}]).status == 404
  end

  # A write token in the default workspace whose seat holds `role`.
  defp seated(ctx, role) do
    raw = "live-seat-#{role}-#{System.unique_integer([:positive])}"
    ws = Barkpark.Tenancy.get_default_workspace()

    {:ok, token} =
      Auth.create_token(raw, "seat #{role}", ctx.dataset, ~w(read write publish), ws.id)

    Barkpark.Tenancy.Membership
    |> Barkpark.Repo.get_by!(principal_id: token.id, principal_type: "api_token")
    |> Ecto.Changeset.change(role: role)
    |> Barkpark.Repo.update!()

    %{ctx | token: raw}
  end

  test "a draft-only seat may not write a live-edit type on any verb or route", ctx do
    ok!(mutate(ctx, [%{"createOrReplace" => doc(ctx, "seat", "admin")}]))
    before = row(ctx, "seat")
    contributor = seated(ctx, "contributor")
    patch = %{"id" => "drafts.seat", "type" => ctx.type, "set" => %{"body" => "c"}}

    for route <- ["/v1/data/mutate/", ctx.prefix <> "/v2025-02-19/data/mutate/"],
        m <- [
          %{"createOrReplace" => doc(ctx, "drafts.seat", "c")},
          %{"create" => doc(ctx, "drafts.fresh", "c")},
          %{"createIfNotExists" => doc(ctx, "drafts.fresh", "c")},
          %{"replace" => doc(ctx, "drafts.seat", "c")},
          %{"patch" => patch},
          %{"patch" => %{patch | "id" => "seat"}}
        ] do
      resp = mutate(contributor, [m], route)
      assert resp.status == 403, "#{route} #{inspect(m)}: #{resp.resp_body}"
      assert json_response(resp, 403)["error"]["reason"] == "publish_not_permitted"
    end

    assert row(ctx, "seat").rev == before.rev
    refute row(ctx, "drafts.seat")
    refute row(ctx, "fresh")
    refute row(ctx, "drafts.fresh")

    # CONTROL: the same token permissions on a member seat write.
    member = seated(ctx, "member")
    ok!(mutate(member, [%{"patch" => patch}]))
    assert body(ctx, "seat") == "c"

    # A type without liveEdit still takes the contributor's draft.
    ok!(mutate(contributor, [%{"createOrReplace" => doc(ctx, "n2", "draft", ctx.other)}]))
    assert row(ctx, "drafts.n2", ctx.other)
  end

  test "the sync mirror (live_edit: :skip) writes what the remote holds", ctx do
    assert {:ok, _} =
             Content.apply_mutations(
               [%{"createOrReplace" => doc(ctx, "drafts.m", "remote")}],
               ctx.dataset,
               ctx.scope ++ [live_edit: :skip]
             )

    assert row(ctx, "drafts.m")
    refute row(ctx, "m")
  end
end
