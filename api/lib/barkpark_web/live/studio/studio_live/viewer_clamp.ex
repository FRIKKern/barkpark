defmodule BarkparkWeb.Studio.StudioLive.ViewerClamp do
  @moduledoc """
  The editor clamp for a non-editing viewer (task-df2ea2e004ff4caf), and
  every other form the Studio draws from a stored version.

  A stored `%Document{}` (or revision) carries every field, private ones
  included, and `Content.doc_to_form/2` keeps them all. A socket that is
  not write-capable (`Caps.write_capable?/2`: a share reader, a read-only
  seat) is a viewer: its document goes through the one field-visibility
  chokepoint (`Envelope.redact/4`) before a form is derived from it. A
  write-capable socket keeps the raw read, because an editor's form must
  hold every field it will save back.

  The leave question (`LeaveScope.moved?/1`) does not make a writer a
  viewer. `Shared.Paper.write_denied?/1` is true under it too, but it is a
  hold on a writer's saves: a form redacted under it was saved after Stay,
  and the save deleted the private fields from the stored document.

  Six views are drawn this way:

    * the Studio's editor (`Shared.rebuild_panes/1`, `editor/2`);
    * the desk's published view (`Desk.PublishedView`, `doc/3`);
    * an old revision on the desk (`Desk.RevisionView`, `doc/3`);
    * the desk's Review changes diff (`Desk.ReviewChanges`, `docs/3`): the
      draft, the published version and old revisions (task-a22c68296c66f720);
    * another writer's save taken into the open editor
      (`Handlers.Lifecycle.doc_updated/2`, `doc/3`);
    * the document read anew for Beta blocks (`Shared.Paper.sync_editor_blocks/2`,
      `doc/3`), which the mode switch calls before it checks Beta is allowed.

  A desk pane's read and a hover's read-ahead (`Desk.PaneComponent.read/5`)
  run outside the socket's process, so they take `viewer/1`'s answer
  instead (task-27aec1c173c4e45d).

  Desk's read-only views use the same projection as its editor (task-1c01f91f5bf0c446).
  """

  require Logger

  alias Barkpark.{Content, Sharing}
  alias Barkpark.Content.TitleDerivation
  alias BarkparkWeb.Studio.Caps
  alias BarkparkWeb.Studio.DeskLive

  @doc """
  The editor map (`%{doc, schema, form, …}`) with its document and form
  redacted for a viewer; unchanged for a write-capable socket.
  """
  def editor(%{doc: %{} = doc} = editor, socket) do
    case viewer(socket) do
      nil ->
        editor

      viewer ->
        schema = editor[:schema]
        doc = for_viewer(doc, schema, viewer)

        %{editor | doc: doc, form: (schema && Content.doc_to_form(doc, schema)) || %{}}
        |> Map.put(:viewer, viewer)
    end
  end

  def editor(editor, _socket), do: editor

  @doc """
  A stored version (`%{content: map}`) to draw with `schema`: its content
  redacted for a viewer, unchanged for a write-capable socket.
  """
  def doc(%{} = doc, schema, socket) do
    case viewer(socket) do
      nil -> doc
      viewer -> for_viewer(doc, schema, viewer)
    end
  end

  def doc(doc, _schema, _socket), do: doc

  @doc """
  `doc/3` over several stored versions with one viewer check; a `nil`
  (no published version) stays `nil`.
  """
  def docs(docs, schema, socket) when is_list(docs) do
    case viewer(socket) do
      nil -> docs
      viewer -> Enum.map(docs, &(&1 && for_viewer(&1, schema, viewer)))
    end
  end

  @doc """
  Who a read outside the socket's process redacts for (a desk pane's read,
  a hover's read-ahead): `nil` for a write-capable socket, else the viewer's
  caller context (`context/1`), for `for_viewer/3`. Asked when the read is
  started.
  """
  def viewer(%{assigns: assigns} = socket) do
    {caps, memberships} = Caps.derive_with_memberships(assigns)
    viewer(socket, caps, memberships)
  end

  @doc """
  Paper history is read-only even for a writer. Only an admin seat can
  inspect an unverified title. Include this decision in Desk's cache keys.
  """
  def revision_viewer(%{assigns: assigns} = socket, "paper") do
    {caps, memberships} = Caps.derive_with_memberships(assigns)

    unless caps.admin and Caps.write_capable?(assigns, caps),
      do: context_from_memberships(socket, memberships)
  end

  def revision_viewer(socket, _type), do: viewer(socket)

  @doc "Apply title provenance before projecting a stored or cached revision."
  def revision_for_viewer(revision, _schema, nil), do: revision

  def revision_for_viewer(revision, schema, %Content.CallerContext{} = viewer) do
    revision
    |> Content.Envelope.revision_source(viewer)
    |> for_viewer(schema, viewer)
  end

  @doc "Recheck the Desk viewer and update its cached capabilities from the same seat read."
  def recheck_desk_viewer(%{assigns: assigns} = socket, context) do
    {caps, memberships, publish?} = Caps.desk_viewer_seats(assigns)

    socket =
      socket
      |> Phoenix.Component.assign(:caps, caps)
      |> DeskLive.set_publish_access(publish?)

    {:ok, viewer(socket, caps, memberships), socket}
  rescue
    e in [DBConnection.ConnectionError, Postgrex.Error, Ecto.QueryError] ->
      Logger.warning("#{context}: viewer not asked, the store failed: " <> Exception.message(e))
      {:error, DeskLive.set_publish_access(socket, false)}
  end

  @doc "Resolve the current read authority and viewer for a live sheet frame."
  def live_sheet_viewer(assigns) do
    with {:ok, socket, caps, memberships} <- read_authority(assigns),
         do: {:ok, viewer(socket, caps, memberships)}
  end

  @doc """
  Who the store is read for now: `{:ok, viewer, reader}`, the viewer of
  `viewer/1` and the caller context a read is scoped to, both from one read of
  the seats, or `:error` when this socket may not read.
  """
  def reader(assigns) do
    with {:ok, socket, caps, memberships} <- read_authority(assigns) do
      viewer = viewer(socket, caps, memberships)

      reader =
        personal_reader(socket.assigns, memberships) || viewer ||
          %{current_context(socket, memberships) | is_admin: caps.admin}

      {:ok, viewer, live_grants(reader)}
    end
  end

  # A person's own token reads as that person, by the rule the page opens a
  # document with (`CallerContext.from_token/2`): on an `owner_scoped` type an
  # admin sees every owner's documents, which the token's own seat never says.
  # Both are asked now: a token without a seat, or whose person is no longer an
  # admin, gets nothing by it. What is read is still redacted for `viewer`.
  defp personal_reader(%{caller_context: %Content.CallerContext{}}, _memberships), do: nil

  defp personal_reader(%{current_workspace: %{id: ws_id}, api_token: %{id: id}}, memberships) do
    Enum.find_value(memberships, fn
      {%Barkpark.Auth.ApiToken{id: ^id, owner_user_id: uid} = token, %{}} when is_binary(uid) ->
        Content.CallerContext.from_token(token, workspace_id: ws_id)

      _ ->
        nil
    end)
  end

  defp personal_reader(_assigns, _memberships), do: nil

  # A grant-admitted socket holds the grants of its mount.
  defp live_grants(%{user_id: uid, grants: [_ | _]} = reader) when is_binary(uid),
    do: %{reader | grants: Barkpark.Access.list_active_grants_for_grantee(uid)}

  defp live_grants(reader), do: reader

  defp read_authority(assigns) do
    # Desk's admission checks the token first on a dual-principal socket.
    assigns =
      if assigns[:desk_seat_only?] == true and not is_nil(assigns[:api_token]),
        do: Map.delete(assigns, :current_user),
        else: assigns

    socket = %{assigns: assigns}
    {caps, memberships} = Caps.derive_with_memberships(assigns)

    if caps.read or classic_docs_share?(assigns) or anonymous_demo?(assigns, caps),
      do: {:ok, socket, caps, memberships},
      else: :error
  end

  defp viewer(%{assigns: assigns} = socket, caps, memberships) do
    unless Caps.write_capable?(assigns, caps), do: context_from_memberships(socket, memberships)
  end

  defp classic_docs_share?(
         %{
           share_access: :read,
           current_workspace: %{slug: workspace},
           current_project: %{slug: project},
           dataset: dataset
         } = assigns
       ) do
    assigns[:desk_seat_only?] != true and Sharing.shared?(workspace, project, dataset, :docs)
  end

  defp classic_docs_share?(_assigns), do: false

  defp anonymous_demo?(assigns, caps) do
    is_nil(assigns[:api_token]) and is_nil(assigns[:current_user]) and
      Caps.write_capable?(assigns, caps)
  end

  @doc """
  The caller context a viewer's document is redacted for: the socket's own
  (`CallerContext.from_conn/1`), with admin visibility withdrawn
  (`CallerContext.without_admin/1`).

  The socket is a viewer because its seat in the workspace it is on does
  not write (`Caps.write_capable?/2`), and a seat that does not write is
  not an admin's. `from_conn/1` grades a service token by its `admin`
  permission alone, apart from that seat, so a token holding `admin` on a
  read-only seat came back `is_admin: true` and `Envelope.redact/4` skipped
  it whole (#35937 round 3).
  """
  def context(socket),
    do: socket |> Content.CallerContext.from_conn() |> Content.CallerContext.without_admin()

  @doc """
  A stored version redacted for `viewer/1`'s answer; unchanged for `nil`.

  Its `title` column goes too when the viewer cannot read it:
    * when the schema declares `title` with a visibility restriction (e.g.
      `private`, `owner_only`, `readable_by`) or the stored value is encrypted
      (`Envelope.redact/4`), the column is cleared to `nil`;
    * for a type with no `title` field, the writer copies the
      `list_preview.title` field's value into it (`TitleDerivation`). When that
      source is hidden, the column is derived again from the redacted content,
      so the pane's header and the document a hover hands to the editor name it
      only by what the viewer may read (#35937 rounds 3–4).
  """
  def for_viewer(doc, _schema, nil), do: doc

  def for_viewer(
        %{type: "paper", title: _, content: _} = doc,
        schema,
        %Content.CallerContext{} = viewer
      ) do
    project_paper(doc, schema, viewer, Content.BoundValues.visible_set(doc, viewer))
  end

  def for_viewer(%{} = doc, schema, %Content.CallerContext{} = viewer) do
    raw = Map.get(doc, :content) || %{}
    content = Content.Envelope.redact_content(doc, schema, viewer)

    doc
    |> Map.put(:content, content)
    |> clamp_title(raw, schema, viewer)
  end

  defp project_paper(doc, schema, viewer, visible) do
    opts = [visible: visible]
    title = Content.Envelope.reader_title(doc, schema, viewer, opts)
    content = Content.Envelope.redact_content(doc, schema, viewer, opts)

    %{doc | title: title, content: content}
    |> clamp_title(doc.content || %{}, schema, viewer)
  end

  # Binding visibility depends on the first row's tenant. Batch within that
  # scope and project in the original list order.
  defp batch_projection(_docs, nil), do: fn doc, _schema -> doc end

  defp batch_projection(docs, viewer) do
    scope = &Map.take(&1, [:workspace_id, :project_id, :dataset_id, :dataset])

    bindings =
      docs
      |> Enum.filter(&match?(%{type: "paper", title: _, content: _}, &1))
      |> Enum.group_by(scope)
      |> Map.new(fn {key, papers} ->
        {key, Content.BoundValues.visible_for_versions(papers, viewer, :published)}
      end)

    fn
      %{type: "paper", title: _, content: _} = doc, schema ->
        project_paper(doc, schema, viewer, Map.fetch!(bindings, scope.(doc)))

      doc, schema ->
        for_viewer(doc, schema, viewer)
    end
  end

  @doc "List reads use the navigation schema for writers and the scoped redaction schema for viewers."
  def list_schema(type, dataset, scope, nil), do: Content.resolve_schema(type, dataset, scope)

  def list_schema(type, dataset, scope, _viewer),
    do: Content.Schema.get_schema_for_redaction(type, dataset, scope)

  @doc """
  `scope` with a `:group_projection` for `viewer`: the function
  `Barkpark.Structure.expand/3` runs over the documents a deferred node reads,
  so a group or a `refList` names only what the viewer may read, redacted as
  `rows/3` does. A type whose schema the viewer cannot read projects to
  nothing. Unchanged for `nil` (a writer).
  """
  def projection_scope(scope, _dataset, nil), do: scope

  def projection_scope(scope, dataset, viewer) do
    Keyword.put(scope, :group_projection, fn type, docs ->
      case list_schema(type, dataset, scope, viewer) do
        {:ok, schema} -> rows(docs, schema, viewer)
        _ -> []
      end
    end)
  end

  @doc "Project list preview rows through their schema."
  def rows(docs, _schema, nil), do: docs
  def rows(_docs, nil, _viewer), do: []

  def rows(docs, schema, viewer) do
    project = batch_projection(docs, viewer)
    Enum.map(docs, &project.(&1, schema))
  end

  @doc "Project hydrated graph titles through each node's schema."
  def graph_titles(docs, viewer, scope) do
    project = batch_projection(docs, viewer)

    schemas =
      Map.new(MapSet.new(docs, &{&1.dataset, &1.type}), fn {dataset, type} = key ->
        {key, Content.resolve_schema(type, dataset, scope)}
      end)

    Map.new(docs, fn doc ->
      title =
        case schemas[{doc.dataset, doc.type}] do
          {:ok, schema} -> project.(doc, schema).title
          _ -> nil
        end

      {doc.id, title}
    end)
  end

  @doc "Project hydrated preview targets through each target type's schema."
  def clamp_preview_targets(found, nil, _dataset, _scope), do: found

  def clamp_preview_targets(found, viewer, dataset, scope) do
    schemas =
      Map.new(MapSet.new(Map.values(found), & &1.type), fn type ->
        {type, list_schema(type, dataset, scope, viewer)}
      end)

    for {id, doc} <- found, {:ok, schema} <- [schemas[doc.type]], into: %{} do
      {id, for_viewer(doc, schema, viewer)}
    end
  end

  # The stored title column is redacted through Envelope.redact/4 first (for a
  # declared restricted `title` field or encrypted value), then — for a type
  # with no `title` field — re-derived from redacted content when its preview
  # source is not readable as stored.
  defp clamp_title(%{content: content} = doc, raw, schema, viewer) do
    if Map.has_key?(doc, :title) do
      title = redact_title_column(doc, schema, viewer)

      title =
        with title when not is_nil(title) <- title,
             nil <- TitleDerivation.title_field(schema),
             field when is_binary(field) <- TitleDerivation.preview_title_field(schema),
             false <- source_readable?(field, raw, content, schema, viewer) do
          TitleDerivation.preview_title(%{content: content}, schema)
        else
          _ -> title
        end

      Map.put(doc, :title, title)
    else
      doc
    end
  end

  defp redact_title_column(doc, schema, viewer) do
    case Content.Envelope.redact(%{"title" => doc.title}, schema, viewer, Map.get(doc, :owner_id)) do
      %{"title" => title} -> title
      _ -> nil
    end
  end

  defp source_readable?(field, raw, content, schema, viewer) do
    Content.Envelope.content_field_readable?(schema, field, viewer) and
      TitleDerivation.preview_title(%{content: raw}, schema) ==
        TitleDerivation.preview_title(%{content: content}, schema)
  end

  # Build the viewer's CallerContext from the exact membership snapshot that
  # `Caps.derive_with_memberships/1` just read, closing the TOCTOU window where
  # a concurrent seat promotion/demotion between `Caps.derive/1` and
  # `CallerContext.from_conn/1` produced a mismatched `%CallerContext{}`
  # (e.g. `roles: ["admin"], is_admin: false`).
  defp context_from_memberships(socket, memberships),
    do: socket |> current_context(memberships) |> Content.CallerContext.without_admin()

  defp current_context(%{assigns: assigns} = socket, memberships) do
    case {Map.get(assigns, :caller_context), Map.get(assigns, :api_token),
          Map.get(assigns, :current_user)} do
      {%Content.CallerContext{} = ctx, _, _} ->
        ctx

      {_, %{id: id, permissions: perms} = token, _} when is_list(perms) ->
        fresh =
          Enum.find_value(memberships, token, fn
            {%Barkpark.Auth.ApiToken{id: ^id} = fresh, _seat} -> fresh
            _ -> nil
          end)

        Content.CallerContext.from_token(fresh)

      {_, _, %{id: uid}} when is_binary(uid) ->
        case user_roles_from_memberships(uid, assigns, memberships) do
          {:ok, roles} ->
            Content.CallerContext.from_user(uid, roles: roles, load_grants: false)

          :fallback ->
            context(socket)
        end

      _ ->
        Content.CallerContext.anonymous()
    end
  end

  defp user_roles_from_memberships(uid, assigns, memberships) do
    case Enum.find(memberships, fn
           {%Barkpark.Accounts.User{id: ^uid}, _membership} -> true
           _ -> false
         end) do
      {_, %{role: role}} when is_binary(role) ->
        {:ok, [role]}

      {_, _no_membership} ->
        {:ok, []}

      nil ->
        case Map.get(assigns, :current_workspace) do
          %{id: id} when is_binary(id) -> :fallback
          _ -> {:ok, []}
        end
    end
  end
end
