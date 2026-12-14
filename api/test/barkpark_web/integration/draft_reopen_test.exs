defmodule BarkparkWeb.Integration.DraftReopenTest do
  @moduledoc """
  A page draft saved through the Core API reopens in a later login session
  exactly as it was left: same `_rev`, same fields, same block placement.

  One member of workspace A logs in at `POST /v1/auth/login`, creates
  `drafts.<id>` of a `page` through the scoped mutate route, and moves one
  block with a `place` op through the document ops route, fenced on `ifRev`.
  They log out at `DELETE /v1/auth/logout`, log in again on a fresh conn and
  read the draft back with `?perspective=drafts`.

  The same draft is then read by callers who must not see it (a workspace-B
  member, an anonymous caller, a workspace-B token on the unscoped route) and
  by one who may (a read-only token of workspace A). Every status and error
  code here is what the real router answers; nothing is stubbed.
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.TenancyFixtures

  alias Barkpark.{Accounts, Auth, Content}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  @ds "production"
  @password "correct horse battery staple"

  # A section in place mode, the shape of priv/portable_doc/goldens/place/01-hero.json.
  @hero %{
    "id" => "hero",
    "type" => "section",
    "layout" => %{
      "mode" => "place",
      "grid" => %{"row" => "md", "gap" => "sm"},
      "frames" => %{
        "wide" => %{
          "cols" => 12,
          "ref" => true,
          "places" => %{
            "hero-title" => %{"area" => [1, 1, 2, 13], "z" => 0},
            "hero-figure" => %{"area" => [2, 1, 7, 13], "z" => 0}
          }
        }
      }
    },
    "blocks" => [
      %{"id" => "hero-title", "type" => "heading", "level" => 1, "text" => "Wind at Alder Pass"},
      %{
        "id" => "hero-figure",
        "type" => "figure",
        "caption" => "Flags at the ridge.",
        "child" => %{
          "id" => "hero-figure-image",
          "type" => "image",
          "src" => "https://example.com/hero-figure-image.png",
          "alt" => "Three flags above a ridge"
        }
      }
    ]
  }

  @fields %{
    "title" => "Wind at Alder Pass",
    "excerpt" => "Three flags, one ridge, and the road that opened in May.",
    "slug" => %{"current" => "wind-at-alder-pass"}
  }

  @intro %{"id" => "intro", "type" => "paragraph", "text" => "The pass is open again."}

  @place_op %{
    "op" => "place",
    "section" => "hero",
    "frame" => "wide",
    "id" => "hero-title",
    "area" => [1, 1, 2, 9],
    "z" => 1
  }

  setup do
    ws_a = create_workspace!("reopen-a-#{System.unique_integer([:positive])}")
    proj_a = create_project!(ws_a, "reopen-a-p-#{System.unique_integer([:positive])}")
    ws_b = create_workspace!("reopen-b-#{System.unique_integer([:positive])}")
    proj_b = create_project!(ws_b, "reopen-b-p-#{System.unique_integer([:positive])}")

    for {ws, proj} <- [{ws_a, proj_a}, {ws_b, proj_b}] do
      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => "page",
            "title" => "Page",
            "fields" => [
              %{"name" => "title", "type" => "string"},
              %{"name" => "excerpt", "type" => "text"},
              %{"name" => "slug", "type" => "slug"},
              %{"name" => "blocks", "type" => "richText", "editor" => "blocks"}
            ]
          },
          @ds,
          workspace_id: ws.id,
          project_id: proj.id
        )
    end

    editor = member!(ws_a, "editor")
    outsider = member!(ws_b, "outsider")

    %{ws_a: ws_a, proj_a: proj_a, ws_b: ws_b, editor: editor, outsider: outsider}
  end

  defp member!(ws, tag) do
    email = "reopen-#{tag}-#{System.unique_integer([:positive])}@example.com"
    {:ok, user} = Accounts.register_user(%{email: email, password: @password})
    Accounts.confirm_provisioned_user(user)
    {:ok, _} = TenancyAuth.create_membership(ws.id, user.id, "member", "user")
    user
  end

  defp login!(conn, email) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post("/v1/auth/login", Jason.encode!(%{email: email, password: @password}))
    |> refute_rate_limited!()
    |> json_response(201)
    |> Map.fetch!("token")
  end

  defp bearer(conn, raw), do: put_req_header(conn, "authorization", "Bearer " <> raw)

  defp post_json(conn, path, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post(path, Jason.encode!(body))
    |> refute_rate_limited!()
  end

  defp read(conn, path), do: conn |> get(path) |> refute_rate_limited!()

  defp scoped(ws, proj), do: "/w/#{ws.slug}/p/#{proj.slug}/v1/data"

  # Session 1 of the editor: log in, create `drafts.<id>`, place one block.
  # Answers the page id, the scoped doc path, the receipt and the login token.
  defp save_draft!(ctx) do
    base = scoped(ctx.ws_a, ctx.proj_a)
    id = "page-#{System.unique_integer([:positive])}"
    doc_path = "#{base}/doc/#{@ds}/page/#{id}"

    token = login!(scoped_conn(), ctx.editor.email)
    conn = bearer(scoped_conn(), token)

    draft =
      Map.merge(@fields, %{
        "_id" => "drafts.#{id}",
        "_type" => "page",
        "blocks" => [@intro, @hero]
      })

    created = post_json(conn, "#{base}/mutate/#{@ds}", %{"mutations" => [%{"create" => draft}]})
    assert created.status == 200, created.resp_body

    %{"result" => %{"_rev" => created_rev}} =
      conn |> read("#{doc_path}?perspective=drafts") |> json_response(200)

    %{"result" => receipt} =
      conn
      |> post_json("#{doc_path}/ops", %{"op" => @place_op, "ifRev" => created_rev})
      |> json_response(200)

    assert receipt["op_kind"] == "place"
    assert receipt["written_doc_id"] == "drafts.#{id}"
    assert is_binary(receipt["rev"]) and receipt["rev"] != created_rev

    %{id: id, doc_path: doc_path, rev: receipt["rev"], token: token}
  end

  # What was sent, with the place op applied: `hero-title` narrowed to eight
  # columns and lifted to z 1, everything else as it went in.
  defp placed_blocks do
    hero =
      put_in(@hero, ["layout", "frames", "wide", "places", "hero-title"], %{
        "area" => [1, 1, 2, 9],
        "z" => 1
      })

    [@intro, hero]
  end

  defp assert_reopened!(resp, saved) do
    assert %{"result" => doc} = json_response(resp, 200)

    assert doc["_id"] == "drafts.#{saved.id}"
    assert doc["_draft"] == true
    assert doc["_rev"] == saved.rev
    assert Map.take(doc, Map.keys(@fields)) == @fields
    assert doc["blocks"] == placed_blocks()
    # The projection Classic reads carries the same placement.
    assert doc["body"]["blocks"] == placed_blocks()
    doc
  end

  defp assert_refused!(resp, status, code) do
    assert resp.status == status, resp.resp_body
    body = Jason.decode!(resp.resp_body)
    refute Map.has_key?(body, "result")
    refute resp.resp_body =~ @fields["excerpt"]
    assert %{"code" => ^code} = body["error"]
    body["error"]
  end

  test "a page draft saved with a place op reopens in a new login session exactly", ctx do
    saved = save_draft!(ctx)

    logout = scoped_conn() |> bearer(saved.token) |> delete("/v1/auth/logout")
    assert json_response(logout, 200) == %{"ok" => true, "revoked" => 1}

    # The first session is gone: its token no longer reads the draft.
    dead = scoped_conn() |> bearer(saved.token) |> read("#{saved.doc_path}?perspective=drafts")
    assert_refused!(dead, 401, "unauthorized")

    # A fresh conn carries nothing from session 1: no cookie, no token.
    token_2 = login!(scoped_conn(), ctx.editor.email)
    refute token_2 == saved.token

    scoped_conn()
    |> bearer(token_2)
    |> read("#{saved.doc_path}?perspective=drafts")
    |> assert_reopened!(saved)
  end

  test "only workspace A reads the draft, and a read-only token cannot write it", ctx do
    saved = save_draft!(ctx)
    draft_query = "?perspective=drafts"

    # A signed-in member of workspace B, on workspace A's scoped route.
    token_b = login!(scoped_conn(), ctx.outsider.email)
    as_b = scoped_conn() |> bearer(token_b) |> read(saved.doc_path <> draft_query)

    assert %{"reason" => "not_a_member"} =
             assert_refused!(as_b, 403, "forbidden")

    # No credential at all.
    anon = scoped_conn() |> read(saved.doc_path <> draft_query)

    assert %{"reason" => "not_a_member"} =
             assert_refused!(anon, 403, "forbidden")

    # The unscoped route resolves a workspace-B token to workspace B, where
    # the page does not exist. A login session is not a bearer there.
    flat = "/v1/data/doc/#{@ds}/page/#{saved.id}" <> draft_query
    raw_b = "reopen-b-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw_b, "reopen-b", @ds, ["read"], ctx.ws_b.id)

    flat_b = scoped_conn() |> bearer(raw_b) |> read(flat)
    assert_refused!(flat_b, 404, "not_found")

    flat_b_login = scoped_conn() |> bearer(token_b) |> read(flat)
    assert_refused!(flat_b_login, 401, "unauthorized")

    # Neither outsider can write the draft either.
    op = %{"op" => @place_op, "ifRev" => saved.rev}
    write_b = scoped_conn() |> bearer(token_b) |> post_json(saved.doc_path <> "/ops", op)
    assert %{"reason" => "not_a_member"} = assert_refused!(write_b, 403, "forbidden")

    # A read-only token of workspace A reads the same revision...
    raw_ro = "reopen-ro-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw_ro, "reopen-ro", @ds, ["read"], ctx.ws_a.id)

    scoped_conn()
    |> bearer(raw_ro)
    |> read(saved.doc_path <> draft_query)
    |> assert_reopened!(saved)

    # ...and is refused the write.
    write_ro = scoped_conn() |> bearer(raw_ro) |> post_json(saved.doc_path <> "/ops", op)
    error = assert_refused!(write_ro, 403, "forbidden")
    assert error["message"] == "token lacks required permission"

    # Nothing above moved the draft.
    scoped_conn()
    |> bearer(raw_ro)
    |> read(saved.doc_path <> draft_query)
    |> assert_reopened!(saved)
  end
end
