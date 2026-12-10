defmodule BarkparkWeb.Studio.StudioLive.Handlers.Doc do
  @moduledoc """
  Publish / unpublish (blast-radius guard) / duplicate. Behaviour-preserving
  extraction of the StudioLive handler bodies.
  """
  import Phoenix.Component, only: [assign: 2]
  import Phoenix.LiveView
  use Gettext, backend: BarkparkWeb.Gettext

  alias Barkpark.Content
  alias Barkpark.Content.Writer
  alias Barkpark.Plugins.Sheets.Session
  alias BarkparkWeb.ScopeHelpers
  alias BarkparkWeb.Studio.SheetGrid.GridData
  alias BarkparkWeb.Studio.StudioLive.Shared
  alias BarkparkWeb.Studio.StudioLive.Shared.Paper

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
            Barkpark.Content.Validation.check_tree(content, title, schema)
        end

      errs = number_type_errors(errs, socket.assigns[:editor_schema], content)
      errs = empty_row_errors(errs, socket.assigns[:editor_schema], content)

      # The workspace's language, once, before any render site (E7, #87).
      errs = BarkparkWeb.StudioLocale.localize_findings(errs)
      warns = BarkparkWeb.StudioLocale.localize_findings(warns)

      socket = assign(socket, validation_warnings: warns)

      case errs do
        errs when errs != %{} ->
          {:noreply,
           socket
           |> assign(validation_errors: errs)
           |> put_flash(:error, gettext("Fix validation errors before publishing"))}

        _ when type == "tag" ->
          if generated_unpublished_tag?(doc, socket),
            do: publish_tag_under_name(socket, doc, title, content),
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

  # [number-fields-hold-numbers] task-63c17c67c6644377. A Classic `number` input
  # is a text input (inputmode=numeric, a pattern the browser never enforces
  # on autosave), and Forms.coerce_params keeps a value it cannot parse as the
  # typed string — so "abc" in a number field was stored, published, and
  # served as {"count": "abc"}. The flat validator is frozen and never
  # type-checks a leaf, so the Studio publish gate refuses it here, inline on
  # the field, before anything is published.
  defp number_type_errors(errs, %{fields: fields}, content)
       when is_list(fields) and is_map(content) do
    Enum.reduce(fields, errs, fn
      %{"type" => "number", "name" => name}, acc when is_binary(name) ->
        case Map.get(content, name) do
          v when is_binary(v) and v != "" ->
            case Map.get(acc, name) do
              list when is_list(list) -> Map.put(acc, name, list ++ ["Must be a number"])
              nil -> Map.put(acc, name, ["Must be a number"])
              _nested -> acc
            end

          _ ->
            acc
        end

      _field, acc ->
        acc
    end)
  end

  defp number_type_errors(errs, _schema, _content), do: errs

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

  defp row_append(list, msg) when is_list(list), do: list ++ [msg]
  defp row_append(%{} = map, msg), do: Map.update(map, :__self__, [msg], &(&1 ++ [msg]))

  defp publish_open_doc(socket) do
    opts = Shared.hook_opts(socket)
    previous_rev = socket.assigns[:editor_doc] && socket.assigns.editor_doc.rev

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
     |> Paper.push_document_revision(previous_rev)
     |> focus_header_after_publish(previous_rev)}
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

  defp publish_tag_under_name(socket, doc, title, content) do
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
        attrs = %{"doc_id" => name, "title" => title, "content" => content}
        publish_opts = [insert_only: true] ++ opts

        result =
          Content.write_and_publish(name, "tag", dataset, publish_opts, fn ->
            Writer.build_document("tag", attrs, dataset, publish_opts)
          end)

        with {:ok, _published} <- result do
          _ = Content.discard_draft(pub_id, "tag", dataset, opts)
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
        Shared.do_unpublish(socket)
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

  def confirm_unpublish(params, socket) do
    doc = socket.assigns[:editor_doc]

    if doc && socket.assigns[:editor_type] do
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
          |> Shared.do_unpublish(force?)
      end
    else
      {:noreply, assign(socket, show_unpublish_guard: false, unpublish_refs: [])}
    end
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

  def duplicate_doc(socket) do
    doc = socket.assigns[:editor_doc]
    type = socket.assigns[:editor_type]

    if doc && type do
      opts = Shared.hook_opts(socket) ++ copy_opts(socket)

      case Content.clone_document(doc, type, socket.assigns.dataset, opts) do
        {:ok, new_doc} ->
          pub_id = Content.published_id(new_doc.doc_id)
          base = Enum.take(socket.assigns.nav_path, length(socket.assigns.nav_path) - 1)
          new_path = base ++ [pub_id]

          {:noreply,
           socket
           |> put_flash(:info, copied_message(socket, new_doc, pub_id))
           |> push_patch(to: Shared.studio_path(socket, new_path, socket.assigns.dataset))}

        {:error, {:halted, reason}} ->
          {:noreply,
           put_flash(socket, :error, gettext("Duplicate cancelled: %{reason}", reason: reason))}

        {:error, _} ->
          {:noreply, put_flash(socket, :error, gettext("Failed to duplicate"))}
      end
    else
      {:noreply,
       put_flash(socket, :error, gettext("Nothing to duplicate — open a document first"))}
    end
  end
end
