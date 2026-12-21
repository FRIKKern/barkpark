defmodule Barkpark.TenancyFixtures do
  @moduledoc """
  Multi-workspace fixtures + the negative cross-workspace leak assertion.

  The legacy test suite seeds single-workspace fixtures (most `create_document`
  calls pass no workspace), so it structurally CANNOT catch a cross-tenant
  leak — a reader that forgot to thread scope returns the same rows whether or
  not the boundary is enforced. This module is the harness the Wave 1.5
  sibling-controller fixes are proved against: it stands up TWO distinct
  workspaces and asserts a read scoped to workspace B never sees workspace A's
  row.

  Usage in a test:

      import Barkpark.TenancyFixtures

      ws_a = create_workspace!()
      proj_a = create_project!(ws_a)
      ws_b = create_workspace!()
      proj_b = create_project!(ws_b)

      {:ok, doc_a} = create_document_in!(ws_a, proj_a, "post", %{"doc_id" => "a1"})

      assert_no_cross_workspace_leak(
        fn scope -> Content.list_documents("post", "test", [perspective: :raw] ++ scope) end,
        ws_a,
        proj_a,
        ws_b,
        proj_b,
        & &1.doc_id,
        doc_a.doc_id
      )
  """

  alias Barkpark.{Content, Media, Tenancy}

  import ExUnit.Assertions
  import Ecto.Query, only: [from: 2]

  @default_dataset "test"

  @doc """
  Create a Workspace with a unique slug (override via `slug`). Raises on a
  changeset error so a test fails loudly at the fixture instead of later.
  """
  @spec create_workspace!(String.t()) :: Tenancy.Workspace.t()
  def create_workspace!(slug \\ unique_slug("ws")) do
    {:ok, ws} = Tenancy.create_workspace(%{slug: slug, name: slug})
    ws
  end

  @doc """
  Create a Project under `workspace` (struct or id) with a unique slug
  (override via `slug`). Raises on a changeset error.
  """
  @spec create_project!(Tenancy.Workspace.t() | binary(), String.t()) :: Tenancy.Project.t()
  def create_project!(workspace, slug \\ unique_slug("proj")) do
    {:ok, project} = Tenancy.create_project(workspace, %{slug: slug, name: slug})
    project
  end

  @doc """
  Create a document STAMPED with the given workspace/project scope. `project`
  may be `nil` for a workspace-only document. Returns `{:ok, doc}`; raises if
  the write fails so a fixture mistake surfaces immediately.

  `attrs` and `dataset` default to a minimal post in the shared `"test"`
  dataset — the dataset string is deliberately the SAME across workspaces so
  isolation must come from `workspace_id`, not the dataset leaf.
  """
  @spec create_document_in!(
          Tenancy.Workspace.t(),
          Tenancy.Project.t() | nil,
          String.t(),
          map(),
          String.t()
        ) :: {:ok, Content.Document.t()}
  def create_document_in!(
        workspace,
        project,
        type \\ "post",
        attrs \\ %{},
        dataset \\ @default_dataset
      ) do
    attrs = Map.put_new(attrs, "title", "fixture doc")

    {:ok, _doc} =
      Content.create_document(type, attrs, dataset, scope_opts(workspace, project))
  end

  @doc """
  Create a media_file row STAMPED with the given workspace/project scope.
  Inserts directly through `MediaFile.changeset` (no disk I/O) so the harness
  stays light — the leak we test is the DB-scope filter, not the upload path.
  Returns `{:ok, media_file}`; raises on failure.
  """
  @spec create_media_file_in!(
          Tenancy.Workspace.t(),
          Tenancy.Project.t() | nil,
          map(),
          String.t()
        ) :: {:ok, Media.Storage.MediaFile.t()}
  def create_media_file_in!(workspace, project, attrs \\ %{}, dataset \\ @default_dataset) do
    suffix = System.unique_integer([:positive])

    attrs =
      %{
        filename: "fixture-#{suffix}.png",
        original_name: "fixture-#{suffix}.png",
        path: "fixtures/#{suffix}.png",
        mime_type: "image/png",
        size: 1
      }
      |> Map.merge(attrs)
      |> Map.put(:workspace_id, workspace.id)
      |> Map.put(:project_id, project && project.id)
      |> Map.put(:dataset, dataset)

    {:ok, _file} =
      %Media.Storage.MediaFile{}
      |> Media.Storage.MediaFile.changeset(attrs)
      |> Barkpark.Repo.insert()
  end

  @doc """
  The reusable negative assertion. Given a `reader` that takes scope opts
  (`[workspace_id: ..., project_id: ...]`) and returns a list of rows, a
  workspace-A fixture, a workspace-B scope, an `id_fun` that extracts the
  comparable id from a row, and the `expected_a_id` of the row created in A:

    1. assert the row IS visible when the reader is scoped to A (sanity — the
       reader actually surfaces the row under its own scope), and
    2. assert the row is NOT visible when the reader is scoped to B (the leak
       guard — B must never see A's row).

  `project_a` / `project_b` may be `nil` for workspace-only scoping.
  """
  @spec assert_no_cross_workspace_leak(
          (keyword() -> [any()]),
          Tenancy.Workspace.t(),
          Tenancy.Project.t() | nil,
          Tenancy.Workspace.t(),
          Tenancy.Project.t() | nil,
          (any() -> any()),
          any()
        ) :: :ok
  def assert_no_cross_workspace_leak(
        reader,
        workspace_a,
        project_a,
        workspace_b,
        project_b,
        id_fun,
        expected_a_id
      )
      when is_function(reader, 1) and is_function(id_fun, 1) do
    a_ids = reader.(scope_opts(workspace_a, project_a)) |> Enum.map(id_fun)
    b_ids = reader.(scope_opts(workspace_b, project_b)) |> Enum.map(id_fun)

    assert expected_a_id in a_ids,
           "expected #{inspect(expected_a_id)} to be visible under workspace A's scope, " <>
             "got #{inspect(a_ids)} — the reader is not surfacing A's own row"

    refute expected_a_id in b_ids,
           "CROSS-WORKSPACE LEAK: #{inspect(expected_a_id)} (created in workspace A) was " <>
             "returned under workspace B's scope — the reader is not threading tenancy scope"

    :ok
  end

  @doc """
  The id of the workspace currently holding the instance-default seat. RAISES
  if the seat is vacant — it never returns `nil`.

  THE SUITE'S EXPLICIT NAME FOR A SCOPE IT USED TO GET BY ACCIDENT
  (task-3a77f0e5bd62c888). `Auth.create_token/5` resolves a `nil` workspace to
  the instance-default one and seats the mint there, so a bare 4-arity
  `Auth.create_token(raw, label, dataset, perms)` has been the suite's idiom
  for "an admin of the default scope" — 551 call sites lean on it, and
  `Barkpark.DataCase`'s `ensure_default_tenancy/0` takes the seat before any
  module's `setup` runs, which is why it works. A test that MEANS the default
  workspace should now say so:

      Barkpark.Auth.create_token(
        raw,
        "label",
        "test",
        perms,
        TenancyFixtures.default_workspace_id!()
      )

  The workspace is `create_token/5`'s FIFTH POSITIONAL argument, a bare
  `binary()` — not a `workspace_id:` option. Passing a keyword list there casts
  to `{:error, %Ecto.Changeset{errors: [workspace_id: {"is invalid", ...}]}}`
  and the caller's `{:ok, _}` match blows up in setup, which is exactly what
  the first draft of this migration did.

  It refuses rather than returning `nil` on a vacant seat on purpose: a `nil`
  workspace_id is not an error at the mint, it is a WORKSPACE-LESS token, and
  every scoped route then answers 403 `not_a_member` far from the fixture that
  caused it. Need the seat established rather than asserted? Call
  `ensure_default_scope!/0` first — this reads, it does not write.
  """
  @spec default_workspace_id!() :: binary()
  def default_workspace_id! do
    case Tenancy.get_default_workspace() do
      nil ->
        raise """
        default_workspace_id!/0: no workspace holds the instance-default seat \
        (`workspaces.is_default == true`, read via \
        `Barkpark.Tenancy.get_default_workspace/0`).

        `Barkpark.DataCase`'s `ensure_default_tenancy/0` normally seats it before \
        your `setup` runs; a test that vacated it (see `vacate_default_seat!/0`) \
        or that runs outside DataCase must call `ensure_default_scope!/0` to \
        establish the seat before asking for its id.
        """

      ws ->
        ws.id
    end
  end

  @doc """
  Ensure the seeded Default Workspace + Project exist for the current test.
  The backfill migration (20260527110200) seeds them in the test DB, so this
  is normally a no-op read; it creates them only when a fresh per-test sandbox
  lacks them, so a Default-scope reader (the flat back-compat path) behaves.
  Returns `{workspace, project}`.
  """
  @spec ensure_default_scope!() :: {Tenancy.Workspace.t(), Tenancy.Project.t()}
  def ensure_default_scope! do
    # `establish_default_workspace!/0`, not `create_workspace!("default")`: since
    # task-566dc5be4871353b the instance-default seat is `workspaces.is_default`
    # (uncast, partial-unique), so minting the SLUG no longer takes the seat and
    # a fixture that only minted the row would hand every caller a
    # `get_default_workspace/0` of nil.
    ws = Tenancy.establish_default_workspace!()

    project =
      case Tenancy.get_default_project() do
        nil -> create_project!(ws, "default")
        project -> project
      end

    {ws, project}
  end

  @doc """
  Vacate the instance-default seat, and return the workspace that held it (or
  `nil`).

  ONE definition of "vacate", because the seat has now moved once. It used to be
  the `default` SLUG, so every suite that needed a vacant seat renamed or deleted
  a row and that was that; task-566dc5be4871353b moved it to the uncast
  `workspaces.is_default` column, and thirteen suites' hand-rolled renames
  silently stopped vacating anything — not one of them failed loudly on the
  property they were pinning, they failed on their own setup, which is the good
  outcome only because the setups happened to assert. Call this instead of
  writing a fourteenth.

  The seat is cleared by a bare `update_all` because that is the ONLY way to
  clear it: no changeset casts the field. The singleton cache is busted after,
  since a raw write bypasses every `Barkpark.Tenancy` path that would.

  It does NOT touch the slug. A caller that also needs the `default` slug free
  (to mint its own `default`-slugged row without colliding on
  `workspaces_slug_index`) renames it separately and explicitly — the two are
  different things now, which is the whole point of the change.
  """
  @spec vacate_default_seat!() :: Tenancy.Workspace.t() | nil
  def vacate_default_seat! do
    held = Tenancy.get_default_workspace()

    # audit(Default) BEFORE the Default row (`Barkpark.Audit.lock_chain!/1`).
    # Two async tests that vacate the seat both update this row; one that had
    # emitted first (holding the chain) waited on the other's row lock while
    # that one waited for the chain to emit: 40P01 (#36749 shard 3). The row
    # is read here, not from the process-wide cache, so the lock names the
    # row this transaction is about to update.
    seat_id =
      Barkpark.Repo.one(from(w in Tenancy.Workspace, where: w.is_default == true, select: w.id))

    if seat_id, do: Barkpark.Audit.lock_chain!(seat_id)

    {_n, _} =
      Barkpark.Repo.update_all(
        from(w in Tenancy.Workspace, where: w.is_default == true),
        set: [is_default: false]
      )

    Tenancy.DefaultScopeCache.invalidate()

    refute Tenancy.get_default_workspace(),
           "vacate_default_seat!/0 did not vacate the seat — the instance-default identity " <>
             "moved again and this fixture no longer knows where it lives"

    held
  end

  @doc """
  Seat a workspace-bound api token as an OWNER of its workspace and hand back
  what it was given, so it pipes onto `Auth.create_token/5`:

      {:ok, _} = Auth.create_token(raw, "label", "production", ["chat"], ws.id) |> owner_seat!()

  A minted token is seated `member` (or `admin` for an `admin` permission
  list); a member seat may not run a chat on a registered host
  (`BarkparkWeb.HostExecutionGate.authorize_turn/2`, task-7efaf895e8bc88e4)
  and only an owner may enroll one.
  Raises unless exactly one seat moved.
  """
  def owner_seat!({:ok, %Barkpark.Auth.ApiToken{} = token} = minted) do
    owner_seat!(token)
    minted
  end

  def owner_seat!(%Barkpark.Auth.ApiToken{id: id, workspace_id: ws_id} = token)
      when is_binary(ws_id) do
    {1, _} =
      Barkpark.Repo.update_all(
        from(m in Tenancy.Membership,
          where:
            m.principal_id == ^id and m.workspace_id == ^ws_id and
              m.principal_type == "api_token"
        ),
        set: [role: "owner"]
      )

    token
  end

  # Build [workspace_id: ..., project_id: ...] from fixtures, dropping a nil
  # project so the opts shape matches the production scope_opts contract.
  defp scope_opts(workspace, nil), do: [workspace_id: workspace.id]
  defp scope_opts(workspace, project), do: [workspace_id: workspace.id, project_id: project.id]

  defp unique_slug(prefix), do: "#{prefix}-#{System.unique_integer([:positive])}"
end
