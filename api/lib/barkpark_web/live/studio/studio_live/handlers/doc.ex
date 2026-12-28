defmodule BarkparkWeb.Studio.StudioLive.Handlers.Doc do
  @moduledoc """
  Publish / unpublish (blast-radius guard) / duplicate. Behaviour-preserving
  extraction of the StudioLive handler bodies.
  """
  import Phoenix.Component, only: [assign: 2]
  import Phoenix.LiveView
  use Gettext, backend: BarkparkWeb.Gettext

  alias Barkpark.Content
  alias Barkpark.Content.{TypeShape, Validation}
  alias Barkpark.Plugins.Sheets.Session
  alias BarkparkWeb.Studio.PublishReview
  alias BarkparkWeb.ScopeHelpers
  alias BarkparkWeb.Studio.Desk.LeaveGuard
  alias BarkparkWeb.Studio.SheetGrid.GridData
  alias BarkparkWeb.Studio.StudioLive.RefusedSave
  alias BarkparkWeb.Studio.StudioLive.Shared
  alias BarkparkWeb.Studio.StudioLive.Shared.Paper
  alias BarkparkWeb.Studio.StudioLive.ViewerClamp

  # A sheet's cells live in its session, not in `editor_form`, and the session
  # persists on a debounce. Flush it first so the published row carries the
  # cells the editor last saw; a failed flush publishes nothing. The field-form
  # validation below reads a form the sheet editor never shows, so it is
  # skipped; the publish wall in `Content.publish_document` still runs.
  def publish(%{assigns: %{editor_type: "sheet", editor_doc: %{} = doc}} = socket) do
    slug = Content.published_id(doc.doc_id)

    case Session.flush(slug, socket.assigns.dataset, GridData.session_scope(%{doc: doc})) do
      :ok ->
        publish_open_doc(socket)

      {:error, _} ->
        {:noreply,
         put_flash(
           socket,
           :error,
           gettext(
             "The sheet's latest edits could not be saved, so it was not published. Try again."
           )
         )}
    end
  end

  def publish(socket) do
    doc = socket.assigns[:editor_doc]
    type = socket.assigns[:editor_type]

    if doc && type do
      content = Content.build_content(socket.assigns.editor_form, socket.assigns[:editor_schema])
      title = Map.get(socket.assigns.editor_form, "title", doc.title)

      # Errors gate the publish; warnings (schema `"level": "warning"`, Gyldendal
      # parity E1.6) ride along in the assign so the bar still shows them after
      # a successful publish — Sanity's warning nags, it never blocks.
      %{errors: errs, warnings: warns} =
        case socket.assigns[:editor_schema] do
          # No resolved schema: the pre-existing dataset lookup, errors only.
          nil ->
            case Content.validate_document(type, title, content, socket.assigns.dataset) do
              {:error, errs} -> %{errors: errs, warnings: %{}}
              _ -> %{errors: %{}, warnings: %{}}
            end

          schema ->
            # The tree reading (E1.11): nested errors gate the publish just
            # like top-level ones, nested warnings only nag.
            Validation.check_tree(content, title, schema)
        end

      errs = TypeShape.add_number_type_errors(errs, content, socket.assigns[:editor_schema])
      errs = empty_row_errors(errs, socket.assigns[:editor_schema], content)
      errs = shape_errors(errs, socket.assigns[:editor_schema], content)

      # The workspace's language, once, before any render site (E7, #87).
      errs = BarkparkWeb.StudioLocale.localize_findings(errs)
      warns = BarkparkWeb.StudioLocale.localize_findings(warns)

      socket = assign(socket, validation_warnings: warns)

      confirming = socket.assigns[:confirming_publish]

      case errs do
        errs when errs != %{} ->
          {:noreply,
           socket
           |> assign(validation_errors: errs)
           |> put_flash(:error, gettext("Fix validation errors before publishing"))}

        _ when type == "tag" and is_map(confirming) ->
          if generated_unpublished_tag?(doc, socket),
            do: publish_tag_under_name(socket, doc, title),
            else: publish_open_doc(socket)

        _ ->
          publish_open_doc(socket)
      end
    else
      # Same rule as the refusal arms above: an ERROR arm of this case already
      # flashes, so a press that never ran must not answer with silence.
      {:noreply, put_flash(socket, :error, gettext("Nothing to publish — open a document first"))}
    end
  end

  # [empty-list-rows] owner ruling #47. Publish refuses an empty row in a
  # scalar or reference list (`Lifecycle` enforces it for every door); here
  # the same finding lands under the row itself, before anything is sent.
  defp empty_row_errors(errs, schema, content) when is_map(schema) and is_map(content) do
    content
    |> Barkpark.Content.EmptyListMembers.findings(schema, include_mixed_references: false)
    |> Enum.reduce(errs, fn %{field: field, index: idx, message: msg}, acc ->
      node =
        case Map.get(acc, field) do
          nil -> %{}
          list when is_list(list) -> %{__self__: list}
          map when is_map(map) -> map
        end

      Map.put(acc, field, Map.update(node, idx, [msg], &row_append(&1, msg)))
    end)
  end

  defp empty_row_errors(errs, _schema, _content), do: errs

  # A value of the wrong shape (a url field holding no http(s) address,
  # `TypeShape.findings/2`) refuses Publish here too, not only greys out
  # the desk's button: a forged press meets the same list the panel shows.
  # Each finding lands at its path in the tree (`links` → 0 → `url`).
  defp shape_errors(errs, schema, content) when is_map(schema) and is_map(content) do
    content
    |> TypeShape.findings(schema)
    |> Enum.reduce(errs, fn %{path: path, message: msg}, acc ->
      put_at(acc, path |> String.trim_leading("/") |> String.split("/") |> Enum.map(&step/1), msg)
    end)
  end

  defp shape_errors(errs, _schema, _content), do: errs

  defp step(seg) do
    case Integer.parse(seg) do
      {i, ""} -> i
      _ -> seg
    end
  end

  defp put_at(node, [key], msg), do: Map.update(node, key, [msg], &row_append(&1, msg))

  defp put_at(node, [key | rest], msg) do
    child =
      case Map.get(node, key) do
        nil -> %{}
        list when is_list(list) -> %{__self__: list}
        map when is_map(map) -> map
      end

    Map.put(node, key, put_at(child, rest, msg))
  end

  defp row_append(list, msg) when is_list(list), do: list ++ [msg]
  defp row_append(%{} = map, msg), do: Map.update(map, :__self__, [msg], &(&1 ++ [msg]))

  defp publish_open_doc(%{assigns: %{confirming_publish: approvals}} = socket)
       when is_map(approvals) do
    opts = PublishReview.opts(socket, socket.assigns.editor_doc.doc_id, Shared.hook_opts(socket))
    previous_rev = socket.assigns[:editor_doc] && socket.assigns.editor_doc.rev
    held = held(socket)

    {:noreply, socket} =
      Shared.do_action(
        socket,
        fn d, t ->
          Content.publish_document(
            Content.published_id(d.doc_id),
            t,
            socket.assigns.dataset,
            opts
          )
        end,
        publish_success_message(
          socket.assigns[:editor_type],
          socket.assigns[:editor_doc],
          socket.assigns.dataset
        )
      )

    # Publish moves the revision outside the editor's save path; tell the
    # open editors, or their next edit pauses for review.
    {:noreply,
     socket
     |> keep_held(held)
     |> Paper.push_document_revision(previous_rev)
     |> focus_header_after_publish(previous_rev)}
  end

  defp publish_open_doc(socket) do
    PublishReview.ask(socket, "publish", socket.assigns.editor_type, [
      socket.assigns.editor_doc.doc_id
    ])
  end

  # Publish takes the stored value and draws the form again from the store. A
  # held field (refused by the store, `RefusedSave`, or typing held over
  # another editor's save, `editor_unsaved_keys`) keeps the text typed there,
  # still not saved, as when publish was pressed (#26163).
  defp held(socket) do
    unsaved = socket.assigns[:editor_unsaved_keys] || MapSet.new()
    keys = Enum.uniq(MapSet.to_list(unsaved) ++ RefusedSave.keys(socket))

    {socket.assigns.editor_doc.doc_id, unsaved,
     Map.take(socket.assigns[:editor_form] || %{}, keys)}
  end

  defp keep_held(socket, {_id, _unsaved, values}) when values == %{}, do: socket

  defp keep_held(socket, {id, unsaved, values}) do
    case socket.assigns[:editor_doc] do
      %{doc_id: now} when is_binary(now) ->
        if Content.published_id(now) == Content.published_id(id),
          do:
            assign(socket,
              editor_form: Map.merge(socket.assigns[:editor_form] || %{}, values),
              editor_unsaved_keys:
                MapSet.union(socket.assigns[:editor_unsaved_keys] || MapSet.new(), unsaved),
              editor_dirty: true
            ),
          else: socket

      _ ->
        socket
    end
  end

  # Unpublish draws the form again from the store too; a held field keeps its
  # typed text there as well (#26163).
  defp unpublish_keeping_held(socket, force?) do
    held = held(socket)
    {:noreply, socket} = Shared.do_unpublish(socket, force?)
    {:noreply, keep_held(socket, held)}
  end

  # The patch after a publish swaps Publish for Unpublish, and the focus left
  # with the removed button, onto <body>. A publish that landed (the revision
  # moved) asks the client to focus the document's header, a non-action
  # element with tabindex=-1: the root layout's `bp:focus-doc-header` listener
  # takes it only while the focus idles on <body>, so a press that kept its
  # button keeps its focus, and Unpublish never gets it.
  defp focus_header_after_publish(socket, previous_rev) do
    case socket.assigns[:editor_doc] do
      %{rev: rev} when is_binary(rev) and rev != previous_rev ->
        push_event(socket, "bp:focus-doc-header", %{})

      _ ->
        socket
    end
  end

  # Owner ruling #58 (2026-10-03): a published sheet is public. The
  # `/sheets/:slug` reader serves only the seeded Default workspace's
  # `production` sheets (`Content.get_public_document/3`), so the flash names
  # that page only where it exists; elsewhere it says what is true today
  # (lead ruling on task-976a2df147626749). A scoped, share-gated sheet reader
  # is the owner's decision.
  @doc false
  def publish_success_message("sheet", doc, dataset) do
    slug = doc && Content.published_id(doc.doc_id)

    if slug && public_sheet_reader?(doc, dataset) do
      gettext(
        "Published. Published sheets are public, so anyone can now read this one at /sheets/%{slug}.",
        slug: slug
      )
    else
      gettext(
        "Published. It is readable through the API under this workspace's sharing rules; this workspace has no public page for sheets yet."
      )
    end
  end

  def publish_success_message(_type, _doc, _dataset), do: gettext("Published")

  defp public_sheet_reader?(%{workspace_id: ws_id}, dataset) when is_binary(ws_id) do
    dataset == Barkpark.Content.Papers.paper_default_dataset() and
      match?(%{id: ^ws_id}, Barkpark.Tenancy.get_default_workspace())
  end

  defp public_sheet_reader?(_doc, _dataset), do: false

  # ── [studio-tag-name-is-the-id] task-655768f4fa3c9fed ─────────────────────
  #
  # The publish wall registers a tag by its DOCUMENT ID, never its title
  # (`Barkpark.Content.TagRegistry`), but Studio's "+" births every document
  # with a generated id (`Writer.generate_id/1`: `tag-<16 hex>`), and nothing
  # in Studio can rename an id. So a tag made in Studio and titled
  # "editorial" published fine and was then refused by name on every document
  # that used it. The first publish of such a tag publishes it under the name
  # its title gives instead, and removes the generated draft.
  @generated_tag_id ~r/\Atag-[0-9a-f]{16}\z/
  @tag_name ~r/\A[a-z0-9-]+\z/

  defp generated_unpublished_tag?(doc, socket) do
    pub_id = Content.published_id(doc.doc_id)

    Regex.match?(@generated_tag_id, pub_id) and
      match?(
        {:error, _},
        Content.get_document(pub_id, "tag", socket.assigns.dataset, Shared.hook_opts(socket))
      )
  end

  defp publish_tag_under_name(socket, doc, title) do
    dataset = socket.assigns.dataset
    opts = Shared.hook_opts(socket)
    pub_id = Content.published_id(doc.doc_id)
    title = String.trim(to_string(title || ""))
    name = Barkpark.Tenancy.slugify(title)

    cond do
      title in ["", "Untitled"] or not Regex.match?(@tag_name, name) ->
        {:noreply,
         put_flash(
           socket,
           :error,
           gettext(
             "Name the tag before publishing. Documents use the tag by a name made from its title (lowercase letters, digits and hyphens), so the title needs at least one letter or digit."
           )
         )}

      tag_name_taken?(name, dataset, opts) ->
        tag_name_taken(socket, name)

      true ->
        opts = PublishReview.opts(socket, pub_id, opts)
        result = Content.Lifecycle.publish_named_tag(pub_id, name, dataset, opts)

        with {:ok, _published} <- result do
          path = rekeyed_path(socket.assigns.nav_path, pub_id, name)

          {:noreply,
           socket
           |> put_flash(
             :info,
             gettext("Published tag “%{name}”. Documents and tasks use it by that name.",
               name: name
             )
           )
           |> push_patch(to: Shared.studio_path(socket, path, dataset))}
        else
          {:error, :publish_review_stale} ->
            socket
            |> put_flash(
              :error,
              gettext(
                "The draft or published version changed. Review changes again before publishing."
              )
            )
            |> PublishReview.ask("publish", "tag", [pub_id])

          {:error, {:draft_twin_exists, _}} ->
            tag_name_taken(socket, name)

          {:error, :conflict} ->
            tag_name_taken(socket, name)

          {:noop, _} ->
            tag_name_taken(socket, name)

          error ->
            {:noreply,
             put_flash(
               socket,
               :error,
               gettext(
                 "Publish failed: the tag “%{name}” could not be saved (%{inspect}). Your draft is unchanged.",
                 name: name,
                 inspect: inspect(error)
               )
             )}
        end
    end
  end

  defp tag_name_taken(socket, name) do
    {:noreply,
     put_flash(
       socket,
       :error,
       gettext(
         "A tag named “%{name}” already exists. Open that tag to change it, or give this one a different title.",
         name: name
       )
     )}
  end

  defp tag_name_taken?(name, dataset, opts) do
    Enum.any?([name, Content.draft_id(name)], fn id ->
      match?({:ok, _}, Content.get_document(id, "tag", dataset, opts))
    end)
  end

  defp rekeyed_path(nav_path, old_id, new_id) when is_list(nav_path) do
    if List.last(nav_path) == old_id,
      do: List.replace_at(nav_path, -1, new_id),
      else: nav_path
  end

  def unpublish(socket) do
    doc = socket.assigns[:editor_doc]
    type = socket.assigns[:editor_type]

    if doc && type do
      published_id = Content.published_id(doc.doc_id)

      refs =
        Content.Graph.reverse_referencers(
          published_id,
          [dataset: socket.assigns.dataset] ++ ScopeHelpers.scope_opts(socket)
        )

      # The desk asks every time, as the TanStack Studio does (its own
      # dialog, `Desk.UnpublishDialog`). The Studio asks only when another
      # document refers to this one.
      if refs == [] and not desk?(socket) do
        unpublish_keeping_held(socket, false)
      else
        {:noreply, assign(socket, show_unpublish_guard: true, unpublish_refs: refs)}
      end
    else
      {:noreply,
       put_flash(socket, :error, gettext("Nothing to unpublish — open a document first"))}
    end
  end

  # `DeskLive` is the only host with a `:desk_base`.
  defp desk?(socket), do: is_binary(socket.assigns[:desk_base])

  def close_unpublish_guard(socket) do
    {:noreply, assign(socket, show_unpublish_guard: false, unpublish_refs: [])}
  end

  # The confirm counts only while the dialog is open and the document is
  # still published, as the dialog showed it (#26387). Otherwise the
  # `disconnect` would rewrite the referrers of a document that stays put.
  def confirm_unpublish(params, socket) do
    doc = socket.assigns[:editor_doc]
    type = socket.assigns[:editor_type]

    if doc && type && socket.assigns[:show_unpublish_guard] == true &&
         published?(socket, doc, type) do
      disconnect? = params["disconnect"] == "true"

      disconnect =
        if disconnect?,
          do:
            Content.disconnect_references(
              doc.doc_id,
              socket.assigns.dataset,
              Shared.disconnect_opts(socket)
            ),
          else: :ok

      case disconnect do
        {:error, {:outside_write_grant, denied}} ->
          {:noreply,
           socket
           |> assign(show_unpublish_guard: false, unpublish_refs: [])
           |> put_flash(:error, Shared.outside_grant_disconnect_message(denied, "unpublished"))}

        {:error, reason} ->
          {:noreply,
           socket
           |> assign(show_unpublish_guard: false, unpublish_refs: [])
           |> put_flash(:error, Content.Errors.to_envelope({:error, reason}).message)}

        :ok ->
          force? = not disconnect? and confirms_referenced_unpublish?(socket)

          socket
          |> assign(show_unpublish_guard: false, unpublish_refs: [])
          |> unpublish_keeping_held(force?)
      end
    else
      {:noreply, assign(socket, show_unpublish_guard: false, unpublish_refs: [])}
    end
  end

  defp published?(socket, doc, type) do
    match?(
      {:ok, %{status: "published"}},
      Content.get_document(
        Content.published_id(doc.doc_id),
        type,
        socket.assigns.dataset,
        ScopeHelpers.scope_opts(socket)
      )
    )
  end

  defp confirms_referenced_unpublish?(socket) do
    assigns = socket.assigns

    assigns[:show_unpublish_guard] == true and
      (assigns[:unpublish_refs] not in [nil, []] or
         BarkparkWeb.Studio.Desk.DocDialog.rows(assigns[:desk_used_in]) != [])
  end

  # The copy's title, which is what the author recognises in the desk; the raw
  # id only for a copy with no title (task-a69f860810cbcfc3).
  defp duplicated_message(%{title: title}, _pub_id) when is_binary(title) and title != "",
    do: gettext("Duplicated as “%{title}”", title: title)

  defp duplicated_message(_doc, pub_id), do: gettext("Duplicated as %{id}", id: pub_id)

  # The desk's copy is the TanStack Studio's (`DocumentPane.tsx` `duplicate`):
  # a uuid id and the source's title as it is. Elsewhere the copy keeps
  # `<type>-<hex>` and the suffix in the Studio language
  # (task-141c0bba8070ef02): it is stored in the title, so the English
  # " (copy)" read English everywhere.
  defp copy_opts(socket) do
    if desk?(socket),
      do: [doc_id: BarkparkWeb.Studio.Desk.NewDoc.mint(), title_suffix: ""],
      else: [title_suffix: gettext(" (copy)")]
  end

  defp copied_message(socket, new_doc, pub_id) do
    if desk?(socket),
      do: gettext("The document was successfully duplicated"),
      else: duplicated_message(new_doc, pub_id)
  end

  @doc """
  The open document read from the store now, for a copy of it, as the page
  reads it when it opens: in the socket's scope, the draft if there is one,
  else the published version, redacted for a viewer (`ViewerClamp`). The
  viewer's access is asked first (`ViewerClamp.reader/1`). `{:ok, doc}`, or
  `{:error, words}` when the viewer may not read, or the store no longer has
  the document the page holds.
  """
  def stored(%{assigns: %{editor_doc: %{doc_id: id} = held, editor_type: type}} = socket) do
    with {:ok, viewer, reader} <- ViewerClamp.reader(socket.assigns),
         scope = Keyword.put(ScopeHelpers.scope_opts(socket), :caller_context, reader),
         {%{} = doc, _, _} <-
           Content.fetch_doc_with_draft(type, id, socket.assigns.dataset, scope),
         true <- place(doc) == place(held) do
      {:ok, ViewerClamp.for_viewer(doc, socket.assigns[:editor_schema], viewer)}
    else
      :error -> {:error, no_access()}
      _ -> {:error, gettext("The document is no longer there")}
    end
  end

  @doc "What a copy says when the viewer may not read."
  def no_access, do: gettext("You don't have access to do that.")

  defp place(doc), do: {Map.get(doc, :workspace_id), Map.get(doc, :project_id)}

  # What the editor typed or cleared that the store has not taken is not in the
  # copy, and the page says so.
  defp name_left_out(socket) do
    case LeaveGuard.not_stored(socket.assigns) do
      nil -> socket
      fields -> put_flash(socket, :error, left_out(desk?(socket), fields))
    end
  end

  # The desk goes on to the copy at once, and the words with the page
  # (`LeaveGuard.done/2`). Elsewhere the page keeps them, and asks before it
  # goes to the copy (`LeaveAsk.params/4`).
  defp left_out(true, fields) do
    gettext(
      "Not saved, so not in the copy and no longer on the page: %{fields}. The original stays as it was last saved.",
      fields: fields
    )
  end

  defp left_out(false, fields) do
    gettext(
      "Not saved, so not in the copy: %{fields}. The original stays as it was last saved.",
      fields: fields
    )
  end

  # The type's rules refused the copy: each field by its title, with its words.
  defp refused_fields(errors, assigns) do
    errors
    |> BarkparkWeb.StudioLocale.localize_findings()
    |> Enum.reduce(%{}, fn {name, said}, acc ->
      Map.update(acc, LeaveGuard.title(assigns, name), List.wrap(said), &(&1 ++ List.wrap(said)))
    end)
    |> Shared.format_field_errors()
  end

  def duplicate_doc(%{assigns: %{editor_doc: %{}, editor_type: type}} = socket)
      when is_binary(type) do
    with {:ok, doc} <- stored(socket) do
      opts = Shared.hook_opts(socket) ++ copy_opts(socket)

      dataset = socket.assigns.dataset

      # A live-edit type's copy is published at once (`Content.LiveEdit.write/4`).
      case Barkpark.Content.LiveEdit.write(type, dataset, Shared.hook_opts(socket), fn ->
             Content.clone_document(doc, type, dataset, opts)
           end) do
        {:ok, new_doc} ->
          pub_id = Content.published_id(new_doc.doc_id)
          base = Enum.take(socket.assigns.nav_path, length(socket.assigns.nav_path) - 1)
          new_path = base ++ [pub_id]

          {:noreply,
           socket
           |> put_flash(:info, copied_message(socket, new_doc, pub_id))
           |> name_left_out()
           |> push_patch(to: Shared.studio_path(socket, new_path, socket.assigns.dataset))}

        {:error, {:halted, reason}} ->
          {:noreply,
           put_flash(socket, :error, gettext("Duplicate cancelled: %{reason}", reason: reason))}

        # A live-edit type's write is a publish (gh-27014).
        {:error, :publish_not_permitted} ->
          {:noreply,
           put_flash(
             socket,
             :error,
             gettext(
               "Your role can edit drafts but cannot publish, unpublish or delete published documents. Ask a workspace admin."
             )
           )}

        {:error, {:schema_validation_failed, errors, _findings}} ->
          why = refused_fields(errors, socket.assigns)
          {:noreply, put_flash(socket, :error, gettext("Failed to duplicate") <> ": " <> why)}

        {:error, _} ->
          {:noreply, put_flash(socket, :error, gettext("Failed to duplicate"))}
      end
    else
      {:error, words} -> {:noreply, put_flash(socket, :error, words)}
    end
  end

  def duplicate_doc(socket) do
    {:noreply, put_flash(socket, :error, gettext("Nothing to duplicate — open a document first"))}
  end
end
