defmodule BarkparkWeb.Studio.Desk.EditorBuild do
  @moduledoc """
  What the desk hands the Studio's pane walk when it loads a document's
  editor (task-9ab81c8272e0aa6b, `/papers/desk-schema-skeleton` S1).

  The desk loads its editor through the Studio (`EditorHost.edit/2` →
  `StudioLive.handle_params/3` → `PaneBuilder.build/3`), and the walk reads
  two things the desk already holds and never draws from the Studio:

    * the Studio's tree (`Structure.build/2`: the schema list, the type
      census, the desk document). The desk built the same tree, with the same
      options, when it built `@desk` (`DeskLive`), and keeps it with the key
      it was built for (`keep/3`);
    * the first page of the list pane in front of the editor. The desk's own
      list pane shows its rows; the Studio's panes are dropped after every
      call the desk hands it (`EditorHost`: `assign(:panes, [])`).

  `opts/3` hands the walk the desk's tree, and asks it not to read that list
  page, only when the tree was built for the same dataset, the same scope
  (workspace, project, caller and grants: `ScopeHelpers.scope_opts/1`), the
  same locale, the same workspace and project rows (their `updated_at`), and
  the same schema table (`schema_version/1`: a schema saved since moves it).
  Anything else, and every caller that is not the desk, gets `[]`: the full
  walk, as before. Every check the walk makes still runs: the dataset
  redirect, enablement gating and the stale-link reveal on the handed tree,
  owner scoping on the editor's own reads, and the caps.

  It also hands the document a hover read under the same key (`HoverRead`,
  S2), to the one load a click on it started and to no other: that editor
  reads no document of its own. The hover's read ran under the same scope,
  with owner scoping; the page drops it when it hears that document changed.
  The same goes for a document the editor opened and left unchanged
  (`KeptOpens`, S3).
  """

  alias Barkpark.Content.SchemaCatalogCache
  alias Barkpark.Content.WriteScope
  alias BarkparkWeb.Studio.Desk.HoverRead
  alias BarkparkWeb.Studio.Desk.KeptOpens

  @typedoc "The desk's tree and the key it was built for."
  @type kept :: %{key: term(), tree: map()}

  @doc "The desk's built tree (before the desk's own titles and normalising), with its key."
  @spec keep(map(), String.t(), keyword(), map()) :: kept()
  def keep(tree, dataset, scope, assigns), do: %{key: key(dataset, scope, assigns), tree: tree}

  @doc """
  The extra `PaneBuilder.build/3` options for this socket's walk over
  `dataset` with `build_opts`: `[gated: tree, editor_only: true, kept_docs: docs]`
  on a match, else `[]`.
  """
  @spec opts(Phoenix.LiveView.Socket.t(), String.t(), keyword()) :: keyword()
  def opts(%{assigns: assigns}, dataset, build_opts) do
    with base when is_binary(base) <- assigns[:desk_base],
         %{gated: %{key: key, tree: tree}} <- assigns[:desk],
         ^key <- key(dataset, Keyword.get(build_opts, :scope, []), assigns) do
      # A hover's read is newer than one the editor opened before.
      kept = Map.merge(KeptOpens.for_load(assigns, key), HoverRead.for_load(assigns, key))
      [gated: tree, editor_only: true, kept_docs: kept]
    else
      _ -> []
    end
  end

  @doc "What the desk's tree, and a hover's document read, were read under."
  @spec key(String.t(), keyword(), map()) :: term()
  def key(dataset, scope, assigns),
    do:
      {dataset, scope, Gettext.get_locale(BarkparkWeb.Gettext),
       updated_at(assigns[:current_workspace]), updated_at(assigns[:current_project]),
       schema_version(scope)}

  @doc """
  The schema table's version (`SchemaCatalogCache.version/0`): a schema write
  anywhere moves it, so a tree built before one is not handed on. It rides the
  per-callback memo the schema catalog reads it through.
  """
  @spec schema_version(keyword()) :: term()
  def schema_version(scope),
    do: WriteScope.request_memo(scope, {:schema_catalog_version}, &SchemaCatalogCache.version/0)

  defp updated_at(%{id: id, updated_at: at}), do: {id, at}
  defp updated_at(_row), do: nil
end
