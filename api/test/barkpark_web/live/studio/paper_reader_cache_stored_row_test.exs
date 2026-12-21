defmodule BarkparkWeb.Studio.PaperReaderCacheStoredRowTest do
  @moduledoc """
  task-4b46da22ae81bc7e — `Papers.reader_html/3` refreshes a stale
  `body_html` cache on read. It wrote back the doc it was HANDED, and the
  Studio hands a write-denied viewer's editor doc, already redacted for that
  viewer. So a read-only viewer who opened a paper with a stale cache deleted
  its private fields from the stored row. Found by rev-rs2 on #35912.

  The refresh now reads the stored row by id and writes the cache into that
  row; it never writes the handed doc. A viewer still sees no private value.
  """
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest

  alias Barkpark.Accounts
  alias Barkpark.Content
  alias Barkpark.Content.{Document, Papers}
  alias Barkpark.Content.Papers.CacheRefresh
  alias Barkpark.Repo
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias Barkpark.Tenancy.{Role, RolePermission}

  @dataset "production"
  @secret "paper-private-value"
  @stale "<p>stale old cache</p>"

  defp para(text),
    do: [
      %{"id" => "p-1", "type" => "paragraph", "content" => [%{"type" => "text", "value" => text}]}
    ]

  # A heading whose `text` is a number: the renderer writes `1` and `1.0`
  # differently, though `1 == 1.0`.
  defp numbered(n),
    do: para("DRAFTPARA") ++ [%{"id" => "h-1", "type" => "heading", "level" => 2, "text" => n}]

  defp row(doc_id),
    do:
      Repo.one!(
        from(d in Document,
          where: d.doc_id == ^doc_id and d.type == "paper" and d.dataset == @dataset
        )
      )

  # The stored row with a private value and a cache no renderer of ours made.
  defp stale_with_secret!(doc_id) do
    row = row(doc_id)

    content =
      (row.content || %{})
      |> Map.put("secret", @secret)
      |> Map.put("body_html", @stale)
      |> Map.delete("body_html_sv")

    row |> Ecto.Changeset.change(content: content) |> Repo.update!()
  end

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "paper",
          "title" => "Papers",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "body_html_sv",
              "title" => "Stamp",
              "type" => "string",
              "private" => true
            },
            %{"name" => "secret", "title" => "Secret", "type" => "string", "private" => true}
          ]
        },
        @dataset
      )

    {:ok, role} =
      Repo.insert(Role.changeset(%Role{}, %{name: "prcreader#{n}", workspace_id: ws.id}))

    {:ok, _} =
      Repo.insert(
        RolePermission.changeset(%RolePermission{}, %{role_id: role.id, action: "read"})
      )

    {:ok, user} =
      Accounts.register_user(%{email: "prc-#{n}@example.com", password: "correct-horse-battery"})

    {:ok, seat} = TenancyAuth.create_membership(ws.id, user.id, "admin", "user")
    {:ok, raw} = Accounts.create_user_session_token(user)

    slug = "prcpaper-#{n}"

    {:ok, _} =
      Content.upsert_paper(
        Barkpark.LabelFixtures.paper_attrs(%{
          slug: slug,
          dataset: @dataset,
          title: "Paper #{n}",
          blocks: para("PUBPARA")
        })
      )

    {:ok, pub} = Content.get_document(slug, "paper", @dataset)

    {:ok, _} =
      Content.upsert_document(
        "paper",
        %{
          "doc_id" => Content.draft_id(slug),
          "title" => pub.title,
          "content" => Map.put(pub.content, "blocks", para("DRAFTPARA"))
        },
        @dataset
      )

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"user_session" => raw}),
     seat: seat,
     role: role.name,
     slug: slug,
     draft: "drafts." <> slug,
     at: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk/paper;#{slug}"}
  end

  describe "reader_html/3, handed a doc that is not the stored row" do
    test "a redacted copy: the stored row keeps its private field, and the cache is refreshed",
         c do
      stored = stale_with_secret!(c.draft)
      redacted = %{stored | content: Map.delete(stored.content, "secret")}

      assert {:ok, html} = Papers.reader_html(redacted, @dataset)
      assert html =~ "DRAFTPARA"
      refute html =~ @secret

      after_read = row(c.draft)
      assert after_read.content["secret"] == @secret
      # The write ran: the stale cache is gone, rendered from the stored row.
      assert after_read.content["body_html"] =~ "DRAFTPARA"

      assert after_read.content["body_html_sv"] ==
               Barkpark.PortableDoc.Render.body_html_render_version()
    end

    test "a viewer cannot replace a private, outdated render stamp", c do
      draft = stale_with_secret!(c.draft)
      content = Map.put(draft.content, "body_html_sv", "private-old-stamp")
      stored = draft |> Ecto.Changeset.change(content: content) |> Repo.update!()

      assert_viewer_preserves_row(stored)
    end

    test "a viewer missing the render stamp cannot overwrite divergent stored HTML", c do
      draft = stale_with_secret!(c.draft)

      content =
        draft.content
        |> Map.put("body_html", "<p>Prose absent from the blocks</p>")
        |> Map.put("body_html_sv", Barkpark.PortableDoc.Render.body_html_render_version())

      stored = draft |> Ecto.Changeset.change(content: content) |> Repo.update!()
      assert {:error, :ambiguous_source} = Papers.reader_html(stored, @dataset)

      assert_viewer_preserves_row(stored)
    end

    test "a copy whose blocks are not the stored blocks: nothing is written", c do
      stored = stale_with_secret!(c.draft)
      other = %{stored | content: Map.put(stored.content, "blocks", para("NOT STORED"))}

      assert {:ok, html} = Papers.reader_html(other, @dataset)
      assert html =~ "NOT STORED"

      after_read = row(c.draft)
      assert after_read.content["body_html"] == @stale
      assert after_read.content["secret"] == @secret
      assert after_read.content["blocks"] == para("DRAFTPARA")
    end

    test "CacheRefresh.refresh/3 returns the write outcome instead of a sentinel :ok", c do
      stored = stale_with_secret!(c.draft)

      assert {:ok, %Document{} = updated} =
               CacheRefresh.refresh(stored, para("DRAFTPARA"), @dataset)

      assert updated.content["body_html"] =~ "DRAFTPARA"
      assert CacheRefresh.refresh(stored, para("DIFFERENT"), @dataset) == :skipped
      assert CacheRefresh.refresh(%Document{}, para("DRAFTPARA"), @dataset) == :skipped
    end

    test "a stale struct (text 1) never stamps its HTML onto a newer row (text 1.0)", c do
      # The read's snapshot: blocks hold the integer 1, the cache is stale.
      stale_with_secret!(c.draft)
      old = set_blocks!(c.draft, numbered(1))

      # A write since: the same blocks with the float 1.0 (`1 == 1.0`), new rev.
      newer = set_blocks!(c.draft, numbered(1.0))
      refute newer.rev == old.rev

      # Loose equality and an unchecked rev wrote `1` HTML onto the `1.0` row.
      assert {:ok, _} = Papers.reader_html(old, @dataset)
      assert CacheRefresh.refresh(old, numbered(1), @dataset) == :skipped
      assert row(c.draft).content["body_html"] == @stale

      # Same rev, blocks only `==`: still not the stored blocks.
      assert CacheRefresh.refresh(newer, numbered(1), @dataset) == :skipped
      assert row(c.draft).content["body_html"] == @stale

      # The newer row's own read is not poisoned, and refreshes its cache.
      assert {:ok, html} = Papers.reader_html(row(c.draft), @dataset)
      refute row(c.draft).content["body_html"] == @stale
      assert {:ok, ^html} = Papers.reader_html(row(c.draft), @dataset)
    end
  end

  defp assert_viewer_preserves_row(stored) do
    schema = Papers.reader_schema(stored, "paper", @dataset)
    visible = Content.Envelope.redact_content(stored, schema, Content.CallerContext.anonymous())
    refute Map.has_key?(visible, "secret")
    refute Map.has_key?(visible, "body_html_sv")
    assert visible["body_html"] == stored.content["body_html"]

    assert {:ok, html} = Papers.reader_html(%{stored | content: visible}, @dataset)
    assert html =~ "DRAFTPARA"
    refute html =~ @secret
    refute html =~ stored.content["body_html_sv"]
    refute html =~ stored.content["body_html"]

    after_read = row(stored.doc_id)
    assert after_read.content == stored.content
    assert after_read.rev == stored.rev
  end

  # Replace the stored blocks under a fresh `rev`, as a real write would.
  defp set_blocks!(doc_id, blocks) do
    row = row(doc_id)
    content = Map.put(row.content || %{}, "blocks", blocks)
    rev = :crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower)
    # `force_change`: Ecto drops a `:map` change that is `==` the old value,
    # and `1.0 == 1`.
    row
    |> Ecto.Changeset.change(rev: rev)
    |> Ecto.Changeset.force_change(:content, content)
    |> Repo.update!()

    row(doc_id)
  end

  test "drafts perspective: a viewer cut to read-only re-reads the paper; the draft row keeps its private field",
       c do
    stale_with_secret!(c.slug)
    stale_with_secret!(c.draft)
    {:ok, view, _} = live(c.conn, c.at)
    render_async(view, 5_000)
    base = String.replace(c.at, ~r{/paper;.*$}, "")

    stale_with_secret!(c.slug)
    stale_with_secret!(c.draft)
    {:ok, _} = c.seat |> Ecto.Changeset.change(role: c.role) |> Repo.update()
    render_patch(view, base)
    render_async(view, 5_000)
    render_patch(view, c.at)
    render_async(view, 5_000)
    send(view.pid, :desk_refresh)
    render_async(view, 5_000)

    html = view |> element("[data-pane-editing]") |> render()
    refute html =~ @secret

    draft = row(c.draft)
    assert draft.content["secret"] == @secret
    assert row(c.slug).content["secret"] == @secret
  end
end
