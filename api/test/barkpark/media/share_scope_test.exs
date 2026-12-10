defmodule Barkpark.Media.Storage.ShareScopeTest do
  @moduledoc """
  P0 cross-workspace share-link WRITE leak (barkpark-ukzs).

  `Share.create/3` and `Share.revoke/3` enable / rotate / disable the
  `content.shareLink.{token,enabled,expiresAt}` on a `mediaCollection`
  document. Before the fix both functions called the inner
  `Collections.get(collection_id, dataset)` with NO scope opts — defaulting to
  `[]` → an unscoped (global + Default-project) read. So a workspace-B writer
  could resolve workspace-A's collection whenever the two shared the
  `dataset` STRING + the collection `doc_id`, then the follow-on
  `Content.upsert_document` write landed on A's row:

    * `Share.create` minted/rotated A's `shareLink.token` and RETURNED that
      token to the wrong (B) tenant.
    * `Share.revoke` flipped A's `shareLink.enabled` to false.

  The controller's `share/2` and `revoke_share/2` actions also dropped
  `scope_opts(conn)` — the sibling reads (`Collections.get`,
  `add_member`/`remove_member`) thread it. The fix threads the
  caller's scope end-to-end: controller → `Share.create/revoke` →
  `Collections.get(collection_id, dataset, opts)`, which already applies the
  scope envelope (the proven sibling path).

  Three guarantees are proved here:

    1. LEAK GATE — a `Share.create` / `Share.revoke` issued in workspace B's
       scope must NOT mint/rotate/revoke workspace A's collection share link
       even though both share the `production` dataset STRING + the same
       collection id (→ `:not_found`, A's row untouched). Confirmed to FAIL
       against the pre-fix unscoped read — see the leak-gate note.
    2. RIGHT-TENANT TOKEN — an in-scope `Share.create` returns a token, and
       that token resolves ONLY against the caller's own collection (never the
       other tenant's same-id collection).
    3. IN-SCOPE — `Share.create` / `Share.revoke` on the caller's own
       collection work (token minted; enabled flipped on then off).
  """
  use Barkpark.DataCase, async: false

  import Barkpark.TenancyFixtures

  alias Barkpark.Content
  alias Barkpark.Content.{Document, Validation}
  alias Barkpark.Media.Storage.Share

  @collection_type "mediaCollection"
  # Deliberately the SAME dataset STRING across workspaces — isolation must
  # come from workspace_id, not the dataset leaf.
  @dataset "production"

  # Create a `mediaCollection` document STAMPED with the given workspace/project
  # scope, carrying an explicit `doc_id` so two workspaces can share the SAME
  # collection id (the leak's precondition). Returns the stored draft doc_id,
  # which is what `Share.create/revoke` + the controller URL `:id` carry.
  defp create_collection!(workspace, project, doc_id, title) do
    {:ok, doc} =
      Content.create_document(
        @collection_type,
        %{"doc_id" => doc_id, "title" => title, "content" => %{"kind" => "folder"}},
        @dataset,
        workspace_id: workspace.id,
        project_id: project.id
      )

    doc.doc_id
  end

  # Re-read a collection row by doc_id WITHOUT any scope filter (raw Repo) so a
  # test can inspect the actual persisted shareLink of a specific tenant's row.
  defp raw_collection(doc_id, workspace_id) do
    import Ecto.Query

    Document
    |> where([d], d.doc_id == ^doc_id and d.type == ^@collection_type)
    |> where([d], d.dataset == ^@dataset and d.workspace_id == ^workspace_id)
    |> Barkpark.Repo.one()
  end

  defp share_link(%Document{content: content}) when is_map(content),
    do: Map.get(content, "shareLink")

  defp share_link(_), do: nil

  defp collection_with_share_link!(workspace, project, token, expires_at) do
    suffix = System.unique_integer([:positive])

    {:ok, doc} =
      %Document{}
      |> Document.changeset(%{
        doc_id: "col-#{suffix}",
        type: @collection_type,
        dataset: @dataset,
        title: "collection #{suffix}",
        status: "draft",
        rev: "rc#{suffix}",
        content: %{
          "kind" => "folder",
          "shareLink" => %{
            "enabled" => true,
            "token" => token,
            "expiresAt" => DateTime.to_iso8601(expires_at)
          }
        },
        workspace_id: workspace.id,
        project_id: project && project.id
      })
      |> Barkpark.Repo.insert()

    doc
  end

  defp unique_token(label) do
    "sharetok-#{label}-#{System.unique_integer([:positive])}-#{:erlang.unique_integer([:positive])}"
  end

  describe "LEAK GATE — share-link writes isolated across workspaces" do
    # PRE-FIX CONFIRMATION (proven by reverting ONLY the controller→Share scope
    # threading + the inner Collections.get opts + the write_opts/1 upsert
    # scope, then re-running): the pre-fix `Share.create/revoke` called
    # `Collections.get(collection_id, dataset)` with opts defaulted to [] →
    # `Scope.scope_to_workspace_or_global(nil, nil)` = the global + DEFAULT-
    # project read. Victim A's collection lives in the DEFAULT workspace —
    # exactly what that unscoped read resolves. So a workspace-B writer's
    # `Share.create` resolved A's Default collection and the follow-on upsert
    # minted `shareLink.token` ON A's ROW (and returned that token to B);
    # `Share.revoke` flipped A's `shareLink.enabled` to false. AGAINST PRE-FIX
    # the `refute share_link(...)` / `assert "enabled" => true` checks below
    # FAIL — B mutated A's Default row. With the fix B's scoped `Collections.get`
    # filters by workspace_id=B and A's Default row is invisible → `:not_found`,
    # A untouched. Leak confirmed-fails-against-prefix.
    test "Share.create scoped to workspace B never mints a token on the Default workspace's same-id collection" do
      {default_ws, default_proj} = ensure_default_scope!()
      ws_b = create_workspace!()
      proj_b = create_project!(ws_b)

      shared_id = "col-#{System.unique_integer([:positive])}"

      # Victim A's collection lives in the DEFAULT workspace — the exact row the
      # pre-fix unscoped read resolves. B never owns this id.
      a_doc_id =
        create_collection!(default_ws, default_proj, shared_id, "Default-workspace collection")

      # B issues create scoped to ITS OWN workspace for A's collection id.
      result =
        Share.create(a_doc_id, @dataset, workspace_id: ws_b.id, project_id: proj_b.id)

      assert result == {:error, :not_found},
             "CROSS-WORKSPACE SHARE LEAK: workspace B minted a share token on " <>
               "the Default workspace's collection (#{inspect(result)})"

      # A's (Default) row must carry NO shareLink — B's write never touched it.
      # This is the line that FAILS against pre-fix (B's unscoped upsert minted
      # a token on A's Default row).
      refute share_link(raw_collection(a_doc_id, default_ws.id)),
             "CROSS-WORKSPACE SHARE LEAK: the Default workspace's collection gained " <>
               "a shareLink from a workspace-B Share.create"
    end

    test "Share.revoke scoped to workspace B never disables the Default workspace's active share link" do
      {default_ws, default_proj} = ensure_default_scope!()
      ws_b = create_workspace!()
      proj_b = create_project!(ws_b)

      shared_id = "col-#{System.unique_integer([:positive])}"

      a_doc_id =
        create_collection!(default_ws, default_proj, shared_id, "Default-workspace collection")

      # A enables its own share link (in A's / Default scope).
      assert {:ok, %{token: a_token}} =
               Share.create(a_doc_id, @dataset,
                 workspace_id: default_ws.id,
                 project_id: default_proj.id
               )

      assert is_binary(a_token)
      assert %{"enabled" => true} = share_link(raw_collection(a_doc_id, default_ws.id))

      # B attempts to revoke A's collection id, scoped to B.
      result =
        Share.revoke(a_doc_id, @dataset, workspace_id: ws_b.id, project_id: proj_b.id)

      assert result == {:error, :not_found},
             "CROSS-WORKSPACE SHARE LEAK: workspace B revoked the Default workspace's " <>
               "share link (#{inspect(result)})"

      # A's share link must still be enabled — B's revoke was a no-op on A. This
      # is the line that FAILS against pre-fix (B's unscoped upsert flipped A's
      # Default row's `enabled` to false).
      default_link = share_link(raw_collection(a_doc_id, default_ws.id))

      assert match?(%{"enabled" => true}, default_link),
             "CROSS-WORKSPACE SHARE LEAK: the Default workspace's share link was " <>
               "disabled by a workspace-B Share.revoke (#{inspect(default_link)})"
    end
  end

  describe "RIGHT-TENANT TOKEN — minted token resolves only against the caller's collection" do
    test "Share.create in A's scope mints a token that resolves to A's collection, not B's same-id collection" do
      ws_a = create_workspace!()
      proj_a = create_project!(ws_a)
      ws_b = create_workspace!()
      proj_b = create_project!(ws_b)

      shared_id = "col-#{System.unique_integer([:positive])}"

      a_doc_id = create_collection!(ws_a, proj_a, shared_id, "Workspace A collection")
      _b_doc_id = create_collection!(ws_b, proj_b, shared_id, "Workspace B collection")

      assert {:ok, %{token: a_token}} =
               Share.create(a_doc_id, @dataset, workspace_id: ws_a.id, project_id: proj_a.id)

      assert is_binary(a_token)

      # A's token landed on A's row…
      assert %{"token" => ^a_token, "enabled" => true} =
               share_link(raw_collection(a_doc_id, ws_a.id))

      # …and NOT on B's same-id collection (no leak the other way).
      assert is_nil(share_link(raw_collection(a_doc_id, ws_b.id))),
             "workspace B's same-id collection unexpectedly carries A's minted token"

      # The token resolves to A's collection through the (token-gated) public
      # read half — proving the right tenant got the live token.
      assert {:ok, %Document{} = resolved} = Share.resolve(a_token, @dataset)
      assert resolved.workspace_id == ws_a.id
      assert resolved.title == "Workspace A collection"
    end
  end

  test "sharing a published collection republishes on an advisory dataset with a missing required field" do
    refute Validation.enforce?(@dataset)
    ws = create_workspace!()
    proj = create_project!(ws)
    scope = [workspace_id: ws.id, project_id: proj.id]
    id = "col-advisory"
    draft_id = create_collection!(ws, proj, id, "Advisory collection")
    assert {:ok, _} = Content.publish_document(id, @collection_type, @dataset, scope)

    assert {:ok, _} =
             Content.upsert_schema(
               %{
                 "name" => @collection_type,
                 "title" => "Collection",
                 "fields" => [
                   %{"name" => "kind", "type" => "string"},
                   %{
                     "name" => "region",
                     "type" => "string",
                     "validation" => %{"required" => true}
                   }
                 ]
               },
               @dataset,
               scope
             )

    assert {:ok, %{token: token}} = Share.create(id, @dataset, scope)
    assert %{"token" => ^token, "enabled" => true} = share_link(raw_collection(id, ws.id))
    refute raw_collection(draft_id, ws.id)

    assert [%{action: "publish"} | _] =
             Content.list_revisions(id, @collection_type, @dataset, scope)
  end

  test "sharing and revoking a published collection preserve its pending edits" do
    ws = create_workspace!()
    proj = create_project!(ws)
    scope = [workspace_id: ws.id, project_id: proj.id]
    id = "col-share-retry"
    draft_id = create_collection!(ws, proj, id, "Retry collection")
    assert {:ok, published} = Content.publish_document(id, @collection_type, @dataset, scope)
    share = fn -> Share.create(id, @dataset, scope) end

    assert {:error, {:halted, "test publish refusal"}} = Barkpark.RefusePublish.run(share)
    refute raw_collection(draft_id, ws.id)
    refute share_link(raw_collection(id, ws.id))

    assert {:ok, _} =
             Content.upsert_document(
               @collection_type,
               %{
                 "doc_id" => id,
                 "title" => "Unpublished title",
                 "content" => Map.put(published.content, "description", "Pending description")
               },
               @dataset,
               scope
             )

    assert %Document{} = original = raw_collection(draft_id, ws.id)
    assert {:error, {:halted, "test publish refusal"}} = Barkpark.RefusePublish.run(share)
    assert raw_collection(draft_id, ws.id) == original
    refute share_link(raw_collection(id, ws.id))

    revisions = Content.list_revisions(id, @collection_type, @dataset, scope)
    assert {:ok, %{token: token}} = share.()
    assert {:ok, %{doc_id: ^id}} = Share.resolve(token, @dataset)
    assert %Document{} = draft = raw_collection(draft_id, ws.id)
    assert draft.id == original.id
    assert draft.title == original.title
    assert Map.delete(draft.content, "shareLink") == original.content
    assert %{"token" => ^token, "enabled" => true} = share_link(draft)
    assert share_link(draft) == share_link(raw_collection(id, ws.id))

    assert [%{action: "update"}, %{action: "publish"} | ^revisions] =
             after_share = Content.list_revisions(id, @collection_type, @dataset, scope)

    assert {:ok, revoked} = Share.revoke(id, @dataset, scope)
    assert {:error, :expired} = Share.resolve(token, @dataset)
    assert %Document{} = draft = raw_collection(draft_id, ws.id)
    assert draft.id == original.id
    assert draft.title == original.title
    assert Map.delete(draft.content, "shareLink") == original.content
    assert %{"token" => ^token, "enabled" => false} = share_link(draft)
    assert share_link(draft) == share_link(revoked)

    assert [%{action: "update"}, %{action: "publish"} | ^after_share] =
             Content.list_revisions(id, @collection_type, @dataset, scope)
  end

  test "publishing a draft saved from an older copy keeps the link revoked" do
    ws = create_workspace!()
    proj = create_project!(ws)
    scope = [workspace_id: ws.id, project_id: proj.id]
    id = "col-stale-draft"
    create_collection!(ws, proj, id, "Published title")
    assert {:ok, _} = Content.publish_document(id, @collection_type, @dataset, scope)
    assert {:ok, %{token: token}} = Share.create(id, @dataset, scope)
    stale = raw_collection(id, ws.id)
    assert {:ok, revoked} = Share.revoke(id, @dataset, scope)

    assert {:ok, _} =
             Content.upsert_document(
               @collection_type,
               %{"doc_id" => id, "title" => "Author edit", "content" => stale.content},
               @dataset,
               scope
             )

    assert {:ok, %{title: "Author edit"} = published} =
             Content.publish_document(id, @collection_type, @dataset, scope)

    assert share_link(published) == share_link(revoked)
    assert {:error, :expired} = Share.resolve(token, @dataset)
  end

  test "publishing a twin keeps a legacy link minted only on the draft" do
    ws = create_workspace!()
    proj = create_project!(ws)
    scope = [workspace_id: ws.id, project_id: proj.id]
    id = "col-draft-only-link"
    draft_id = create_collection!(ws, proj, id, "Published folder")
    assert {:ok, published} = Content.publish_document(id, @collection_type, @dataset, scope)
    refute Map.has_key?(published.content, "shareLink")

    assert ^draft_id = create_collection!(ws, proj, id, "Edited folder")
    assert {:ok, %{token: token}} = Share.create(draft_id, @dataset, scope)
    assert {:ok, %{doc_id: ^draft_id}} = Share.resolve(token, @dataset)

    assert {:ok, _} = Content.publish_document(id, @collection_type, @dataset, scope)
    assert {:ok, %{doc_id: ^id, title: "Edited folder"}} = Share.resolve(token, @dataset)
  end

  for operation <- [:create, :revoke] do
    test "#{operation} retries after an author publishes and preserves the edit" do
      ws = create_workspace!()
      proj = create_project!(ws)
      scope = [workspace_id: ws.id, project_id: proj.id]
      id = "col-share-publish-race"
      create_collection!(ws, proj, id, "Published title")
      assert {:ok, _} = Content.publish_document(id, @collection_type, @dataset, scope)
      assert {:ok, %{token: original_token}} = Share.create(id, @dataset, scope)

      result =
        with_author_publishes(id, scope, ["Author edit"], fn ->
          apply(Share, unquote(operation), [id, @dataset, scope])
        end)

      assert_received {:author_published, {:ok, %{title: "Author edit"} = published}}
      assert published.content["description"] == "Author edit"
      assert %{title: "Author edit", content: content} = raw_collection(id, ws.id)
      assert Map.delete(content, "shareLink") == Map.delete(published.content, "shareLink")

      case unquote(operation) do
        :create ->
          assert {:ok, %{token: token}} = result
          assert {:ok, %{doc_id: ^id}} = Share.resolve(token, @dataset)

        :revoke ->
          assert {:ok, _} = result
          assert {:error, :expired} = Share.resolve(original_token, @dataset)
      end
    end
  end

  test "sharing returns a revision mismatch when the retry also races an author publish" do
    ws = create_workspace!()
    proj = create_project!(ws)
    scope = [workspace_id: ws.id, project_id: proj.id]
    id = "col-share-retry-exhausted"
    create_collection!(ws, proj, id, "Published title")
    assert {:ok, _} = Content.publish_document(id, @collection_type, @dataset, scope)

    result =
      with_author_publishes(id, scope, ["First edit", "Second edit"], fn ->
        Share.create(id, @dataset, scope)
      end)

    assert_received {:author_published, {:ok, %{title: "First edit", rev: first_rev}}}
    assert_received {:author_published, {:ok, %{title: "Second edit"} = latest}}
    assert {:error, {:rev_mismatch, %{expected: ^first_rev, actual: actual}}} = result
    assert actual == latest.rev
    assert %{rev: ^actual, title: "Second edit", content: content} = raw_collection(id, ws.id)
    assert content == latest.content
    refute Map.has_key?(content, "shareLink")
  end

  defp with_author_publishes(id, scope, edits, operation) do
    handler = %{
      handler_id: {__MODULE__, make_ref()},
      pid: self(),
      id: id,
      scope: scope,
      edits: edits
    }

    :ok = attach_author_publish(handler)

    try do
      operation.()
    after
      :telemetry.detach(handler.handler_id)
    end
  end

  defp attach_author_publish(handler) do
    :telemetry.attach(
      handler.handler_id,
      [:barkpark, :repo, :query],
      &__MODULE__.publish_after_read/4,
      handler
    )
  end

  @doc false
  def publish_after_read(
        _event,
        _measurements,
        %{source: "documents", params: [id, @collection_type | _]},
        %{pid: pid, handler_id: handler_id, id: id, scope: scope, edits: [edit | remaining]} =
          handler
      )
      when pid == self() do
    # Only the read that supplies the share snapshot can start an author publish.
    unless Repo.in_transaction?() do
      :ok = :telemetry.detach(handler_id)

      {:ok, _} =
        Content.upsert_document(
          @collection_type,
          %{
            "doc_id" => id,
            "title" => edit,
            "content" => %{"kind" => "folder", "description" => edit}
          },
          @dataset,
          scope
        )

      send(
        pid,
        {:author_published, Content.publish_document(id, @collection_type, @dataset, scope)}
      )

      if remaining != [], do: attach_author_publish(%{handler | edits: remaining})
    end
  end

  def publish_after_read(_event, _measurements, _metadata, _config), do: :ok

  test "a refusal to update the draft share link rolls back the published share" do
    ws = create_workspace!()
    proj = create_project!(ws)
    scope = [workspace_id: ws.id, project_id: proj.id]
    id = "col-refused-draft-sync"
    draft_id = create_collection!(ws, proj, id, "Published title")
    assert {:ok, _} = Content.publish_document(id, @collection_type, @dataset, scope)
    assert ^draft_id = create_collection!(ws, proj, id, "Reject share link update")

    published = raw_collection(id, ws.id)
    draft = raw_collection(draft_id, ws.id)
    revisions = Content.list_revisions(id, @collection_type, @dataset, scope)

    assert {:error, {:halted, "test draft update refusal"}} =
             Barkpark.PluginEnv.run_with([__MODULE__], fn ->
               Share.create(id, @dataset, scope)
             end)

    assert raw_collection(id, ws.id) == published
    assert raw_collection(draft_id, ws.id) == draft
    assert Content.list_revisions(id, @collection_type, @dataset, scope) == revisions
  end

  @doc false
  def lifecycle_hooks, do: %{before_save: [&__MODULE__.refuse_draft_share_link/1]}

  @doc false
  def refuse_draft_share_link(%{doc: %{"title" => "Reject share link update"}}),
    do: {:halt, "test draft update refusal"}

  def refuse_draft_share_link(_payload), do: :ok

  describe "EXPIRY — a share link whose expiresAt is in the past is refused" do
    # WHY THE FIXTURE IS WRITTEN BY HAND. `Share.create/3` only ever mints
    # `DateTime.utc_now() |> DateTime.add(ttl, :second)` with a POSITIVE ttl,
    # so no call to it can produce a past `expiresAt` — which is exactly why
    # `share_active?/1`'s time comparison had no subject and could be deleted
    # with the whole media fence still green. A test routed through the minting
    # path would reproduce that blind spot, so the shareLink map is inserted
    # straight through the changeset, the same shape
    # `media_collections_share_view_scope_test.exs` uses. `Share.resolve/2`
    # reads exactly these three keys.
    test "Share.resolve/2 returns {:error, :expired} for a shareLink whose expiresAt is in the past" do
      ws = create_workspace!()
      proj = create_project!(ws)

      # THE FLOOR. An enabled link with a FUTURE expiresAt built by this very
      # helper must resolve, or the :expired verdict below would be satisfied
      # by a fixture the resolver cannot read at all (wrong key, wrong dataset,
      # unreadable row) rather than by the expiry comparison.
      live_token = unique_token("live")

      live =
        collection_with_share_link!(
          ws,
          proj,
          live_token,
          DateTime.add(DateTime.utc_now(), 3600, :second)
        )

      live_result = Share.resolve(live_token, @dataset)

      assert match?({:ok, %Document{}}, live_result),
             "the hand-written shareLink fixture is unreadable by Share.resolve/2 " <>
               "(got #{inspect(live_result)}), so the :expired assertion below " <>
               "would prove nothing about expiry"

      {:ok, resolved} = live_result
      assert resolved.doc_id == live.doc_id

      # THE SUBJECT. Same helper, same enabled flag, same parseable ISO8601 —
      # the ONLY difference is that the instant is behind now.
      expires_at = DateTime.add(DateTime.utc_now(), -3600, :second)
      expired_token = unique_token("expired")
      expired = collection_with_share_link!(ws, proj, expired_token, expires_at)

      # Criterion 1's CHECK, asserted rather than assumed: the persisted
      # expiresAt is demonstrably behind the clock at assertion time.
      %Document{content: %{"shareLink" => %{"expiresAt" => persisted}}} =
        Barkpark.Repo.get!(Document, expired.id)

      assert {:ok, persisted_at, _} = DateTime.from_iso8601(persisted)

      assert DateTime.compare(persisted_at, DateTime.utc_now()) == :lt,
             "the fixture's expiresAt (#{persisted}) is not in the past, so this " <>
               "test would pass against a resolver with no expiry check at all"

      assert Share.resolve(expired_token, @dataset) == {:error, :expired},
             "an EXPIRED share link resolved — Share.share_active?/1 let a shareLink " <>
               "whose expiresAt is #{persisted} (behind now) through, so the " <>
               "{:error, :expired} branch of Share.resolve/2 is unreachable"
    end
  end

  describe "IN-SCOPE — share create/revoke work on the caller's own collection" do
    test "create then revoke flips enabled true → false on the caller's own collection" do
      ws = create_workspace!()
      proj = create_project!(ws)

      doc_id =
        create_collection!(
          ws,
          proj,
          "col-#{System.unique_integer([:positive])}",
          "Own collection"
        )

      assert {:ok, %{token: token, shareUrl: share_url}} =
               Share.create(doc_id, @dataset, workspace_id: ws.id, project_id: proj.id)

      assert is_binary(token)
      assert share_url =~ token
      assert %{"enabled" => true, "token" => ^token} = share_link(raw_collection(doc_id, ws.id))
      assert {:ok, %{doc_id: ^doc_id}} = Share.resolve(token, @dataset)

      assert {:ok, %Document{}} =
               Share.revoke(doc_id, @dataset, workspace_id: ws.id, project_id: proj.id)

      assert %{"enabled" => false} = share_link(raw_collection(doc_id, ws.id))
    end
  end
end
