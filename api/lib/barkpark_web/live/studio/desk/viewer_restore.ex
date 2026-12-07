defmodule BarkparkWeb.Studio.Desk.ViewerRestore do
  @moduledoc """
  Restores the active desk editor document and form when a restricted viewer
  regains write access (`desk_viewer` transitions from `%CallerContext{}` back
  to `nil`).

  Reloads both the active draft and published versions under the newly verified
  permissions, merges readable pending edits from `editor_form` onto the freshly
  reloaded unredacted form via `ViewerRestore.ListMerge`, and recomputes
  `desk_changes` even while Review changes is closed.
  """

  import Phoenix.Component, only: [assign: 2]

  require Logger

  alias Barkpark.Content
  alias Barkpark.Content.CallerContext
  alias Barkpark.Content.Envelope
  alias Barkpark.Content.TitleDerivation
  alias BarkparkWeb.ScopeHelpers
  alias BarkparkWeb.Studio.Desk.HistoryPanel
  alias BarkparkWeb.Studio.Desk.PublishedView
  alias BarkparkWeb.Studio.Desk.ReviewChanges
  alias BarkparkWeb.Studio.Desk.RevisionView
  alias BarkparkWeb.Studio.Desk.ViewerRestore.ListMerge
  alias BarkparkWeb.Studio.StudioLive.Handlers.Lifecycle
  alias BarkparkWeb.Studio.StudioLive.Handlers.TextConfirmed
  alias BarkparkWeb.Studio.StudioLive.Shared
  alias BarkparkWeb.Studio.StudioLive.ViewerClamp

  @doc """
  Reloads active draft and published versions for `socket` on viewer promotion.
  Returns `{:ok, socket}` on success (with zero DB queries when no document is
  open) or `:error` if the store raises a connection/query error.
  """
  def restore(%{assigns: %{editor_doc: %{} = old_doc} = assigns} = socket, previous_viewer) do
    case active_doc_target(assigns, old_doc) do
      {dataset, type, doc_id} ->
        pub_id = Content.published_id(doc_id)

        try do
          scope_opts = reload_scope_opts(socket)
          draft_r = Content.get_document(Content.draft_id(pub_id), type, dataset, scope_opts)
          pub_r = Content.get_document(pub_id, type, dataset, scope_opts)

          {fresh_doc, is_draft, pub_doc} =
            case {draft_r, pub_r} do
              {{:ok, draft}, {:ok, pub}} -> {draft, true, pub}
              {{:ok, draft}, _} -> {draft, true, nil}
              {_, {:ok, pub}} -> {pub, false, pub}
              _ -> {nil, false, nil}
            end

          case fresh_doc do
            nil ->
              {:ok, socket |> assign(desk_viewer: nil) |> ReviewChanges.recompute_changes(nil)}

            %{} ->
              has_published = not is_nil(pub_doc)
              published_doc = if is_draft and has_published, do: pub_doc, else: nil

              desk_published =
                if is_draft and has_published,
                  do: %{key: {dataset, type, pub_id}, doc: pub_doc},
                  else: nil

              schema = assigns[:editor_schema]
              old_form = assigns[:editor_form] || %{}
              row_tags = assigns[:desk_row_tags]
              old_base_doc = Lifecycle.seen_doc(assigns) || old_doc

              form =
                restore_form(old_form, old_base_doc, fresh_doc, schema, previous_viewer, row_tags)

              form_changed? = form != old_form

              restored =
                socket
                |> assign(
                  desk_viewer: nil,
                  desk_row_tags: nil,
                  editor_doc: fresh_doc,
                  editor_is_draft: is_draft,
                  editor_has_published: has_published,
                  editor_form: form,
                  editor_form_gen: Shared.next_form_gen(socket, form_changed?),
                  editor_store_doc: nil,
                  editor_store_over: nil,
                  published_doc: published_doc,
                  desk_published: desk_published,
                  content_preview_rendered: nil
                )
                |> ReviewChanges.recompute_changes(nil)
                |> maybe_refresh_cached_views()
                |> maybe_refresh_review_panel()
                |> TextConfirmed.redrawn(socket)

              {:ok, restored}
          end
        rescue
          error in [DBConnection.ConnectionError, Postgrex.Error, Ecto.QueryError] ->
            Logger.warning(
              "desk viewer upgrade: active document reload failed: #{Exception.message(error)}"
            )

            :error
        end

      nil ->
        {:ok, socket |> assign(desk_viewer: nil) |> ReviewChanges.recompute_changes(nil)}
    end
  end

  def restore(socket, _previous_viewer) do
    {:ok, socket |> assign(desk_viewer: nil) |> ReviewChanges.recompute_changes(nil)}
  end

  defp active_doc_target(%{editing: {dataset, type, id}}, _doc)
       when is_binary(dataset) and is_binary(type) and is_binary(id),
       do: {dataset, type, id}

  defp active_doc_target(%{dataset: dataset, editor_type: type}, %{doc_id: id})
       when is_binary(dataset) and is_binary(type) and is_binary(id),
       do: {dataset, type, id}

  defp active_doc_target(_assigns, _doc), do: nil

  defp reload_scope_opts(%{assigns: %{current_workspace: %{}}} = socket),
    do: ScopeHelpers.scope_opts(socket)

  defp reload_scope_opts(%{assigns: assigns}), do: assigns[:scope] || []

  defp maybe_refresh_review_panel(%{assigns: %{desk_review: %{}}} = socket) do
    ReviewChanges.follow(socket)
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error, Ecto.QueryError] ->
      Logger.warning("desk: review changes was not read again: #{Exception.message(error)}")
      socket
  end

  defp maybe_refresh_review_panel(socket), do: socket

  defp maybe_refresh_cached_views(socket) do
    socket
    |> refresh_history_view()
    |> refresh_revision_view()
    |> refresh_published_view()
  end

  defp refresh_history_view(%{assigns: %{desk_history: %{}}} = socket) do
    socket |> assign(desk_history: nil) |> HistoryPanel.load()
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error, Ecto.QueryError] ->
      Logger.warning(
        "desk: history was not read again on viewer upgrade: #{Exception.message(error)}"
      )

      assign(socket, desk_history: nil)
  end

  defp refresh_history_view(socket), do: socket

  defp refresh_revision_view(%{assigns: %{desk_revision: %{}}} = socket) do
    RevisionView.load(socket)
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error, Ecto.QueryError] ->
      Logger.warning(
        "desk: revision view was not read again on viewer upgrade: #{Exception.message(error)}"
      )

      socket
  end

  defp refresh_revision_view(socket), do: socket

  defp refresh_published_view(%{assigns: %{desk_published_view: %{}}} = socket) do
    PublishedView.follow(socket)
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error, Ecto.QueryError] ->
      Logger.warning(
        "desk: published view was not read again on viewer upgrade: #{Exception.message(error)}"
      )

      socket
  end

  defp refresh_published_view(socket), do: socket

  defp restore_form(old_form, old_doc, fresh_doc, schema, previous_viewer, row_tags) do
    fresh_base = Content.doc_to_form(fresh_doc, schema)
    clamped_fresh_base = clamped_form(fresh_doc, schema, previous_viewer)
    old_base = Content.doc_to_form(old_doc, schema)
    old_form = if is_map(old_form), do: old_form, else: %{}
    owner_id = Map.get(fresh_doc, :owner_id) || Map.get(old_doc, :owner_id)

    redacted_old =
      case previous_viewer do
        %CallerContext{} ->
          old_form
          |> Map.drop(["title", "status"])
          |> Envelope.redact(schema, previous_viewer, owner_id)

        _ ->
          Map.drop(old_form, ["title", "status"])
      end

    merged =
      ListMerge.merge_map(fresh_base, clamped_fresh_base, redacted_old, old_base, [], row_tags)

    preserve_restored_title(
      merged,
      old_form,
      old_base,
      fresh_doc,
      schema,
      previous_viewer,
      owner_id
    )
  end

  defp clamped_form(fresh_doc, schema, %CallerContext{} = viewer),
    do: fresh_doc |> ViewerClamp.for_viewer(schema, viewer) |> Content.doc_to_form(schema)

  defp clamped_form(fresh_doc, schema, _viewer), do: Content.doc_to_form(fresh_doc, schema)

  defp preserve_restored_title(
         form,
         old_form,
         old_base,
         fresh_doc,
         schema,
         previous_viewer,
         owner_id
       ) do
    old_title = Map.get(old_form, "title")
    old_base_title = Map.get(old_base, "title") || ""

    derived_clamped? =
      case previous_viewer do
        %CallerContext{} ->
          clamped_fresh = ViewerClamp.for_viewer(fresh_doc, schema, previous_viewer)

          is_nil(TitleDerivation.title_field(schema)) and
            (clamped_fresh.title || "") != (Map.get(fresh_doc, :title) || "")

        _ ->
          false
      end

    title_readable? =
      case previous_viewer do
        %CallerContext{} ->
          Map.has_key?(
            Envelope.redact(%{"title" => old_title}, schema, previous_viewer, owner_id),
            "title"
          )

        _ ->
          true
      end

    if is_binary(old_title) and old_title != old_base_title and not derived_clamped? and
         title_readable? do
      Map.put(form, "title", old_title)
    else
      form
    end
  end
end
