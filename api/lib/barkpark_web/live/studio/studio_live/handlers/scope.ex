defmodule BarkparkWeb.Studio.StudioLive.Handlers.Scope do
  @moduledoc """
  Pane navigation + workspace/project/dataset scope switch + switcher create
  affordances. Behaviour-preserving extraction of the StudioLive handler bodies.
  """
  use Gettext, backend: BarkparkWeb.Gettext
  import Phoenix.Component, only: [assign: 2]
  import Phoenix.LiveView

  require Logger

  alias Barkpark.Auth.ApiToken
  alias Barkpark.Tenancy
  alias BarkparkWeb.Studio.Caps
  alias BarkparkWeb.Studio.Desk.Text
  alias BarkparkWeb.Studio.ScopeResolver
  alias BarkparkWeb.Studio.StudioLive.Shared
  alias BarkparkWeb.StudioChrome

  # `switch_workspace/2`'s single answer to not-found AND refused — see the
  # note above that function (no existence oracle).
  @switch_workspace_refusal "Could not open that workspace — it does not exist, or you do not have access to it"

  def select(%{"pane" => pane_str, "id" => id}, socket) do
    case Integer.parse(pane_str) do
      {pane_idx, ""} when pane_idx >= 0 ->
        # The clicked pane's own address (`:path`, stamped by PaneBuilder.build/3
        # from the NORMALIZED segments) is the prefix — never a slice of the raw
        # URL by rendered index, which appended the id whenever the desk had
        # normalized a demoted type into its group (#35b). The fallback keeps the
        # old formula for a pane built without the stamp (plugin panes that
        # bypass build/3).
        prefix =
          case Enum.at(socket.assigns[:panes] || [], pane_idx) do
            %{path: path} when is_list(path) -> path
            _ -> Enum.take(socket.assigns.nav_path, pane_idx)
          end

        new_path = prefix ++ [id]

        # spd-bl-focus-after-select — THE DECISION, bucket by bucket (full
        # write-up in studio_focus_after_select_test.exs):
        #   wide/standard  -> the clicked row survives the patch (it
        #                     re-renders wearing aria-current), but its pane
        #                     column is re-inserted when the root pane
        #                     collapses into its strip, and a moved node
        #                     loses focus. The #studio-panes hook
        #                     (WidthBucket) gives it back after the patch
        #                     (task-6d3bd0c5d673c16f), so nothing here.
        #   narrow/phone   -> the clicked row is DESTROYED (the pane strips
        #                     at narrow and hides at phone), so focus falls
        #                     to <body>. The strip is refused as a target —
        #                     its activation truncates the document segment,
        #                     i.e. focusing it puts "close the document"
        #                     under the keyboard user's hands — and at phone
        #                     no pane element exists at all. The mark lands
        #                     on the opened document's own header instead
        #                     (document_header/1), which announces the title.
        # One-shot like focus_pane_idx: expand_pane and a width-bucket flip
        # spend it, so it never re-fires on an unrelated re-render.
        # spd-w18-bl-select-detects-dead-destination — THE NAVIGATION RECEIPT.
        #
        # `push_patch/2` is fire-and-forget: it hands the destination to
        # `handle_params/3` and returns. If that transition RAISES, the
        # LiveView process dies before anything is flushed, so the browser
        # keeps the old URL, the row never wears `aria-current`, and the
        # console stays silent — a crashing destination is byte-identical to
        # a dead button (measured: 8s of nothing clicking the …Rest row while
        # `/studio/rest` 500'd, spd-w18-nil-icon-500).
        #
        # So select/2 does not merely fire. It writes a RECEIPT naming the row
        # it just asked for, and the destination's own `handle_params/3` is
        # the only thing that can settle it (`settle_pending_select/2` below,
        # called from `StudioLive.handle_params/3`):
        #
        #   * transition returns  -> the receipt is TORN UP. Nothing else
        #                            changes; this is every navigation today.
        #   * transition RAISES   -> the receipt is still open, so we know
        #                            WHICH row the user clicked, and the raise
        #                            is converted into a named flash instead
        #                            of a dead process. The receipt is the
        #                            answer to "how does select learn": the
        #                            rescue is licensed by, and names, the
        #                            intent select recorded.
        #
        # The receipt is one-shot and scoped: a `handle_params` with NO open
        # receipt (mount, back/forward, a scope switch) is NOT rescued — a
        # crash there must still crash, because swallowing it would leave the
        # socket un-built and the next render would die anyway, further from
        # the cause.
        {:noreply,
         socket
         |> assign(
           focus_pane_idx: nil,
           focus_doc_on_open: socket.assigns[:width_bucket] in ["narrow", "phone"],
           pending_select: %{id: id, path: new_path},
           nav_error: nil
         )
         |> push_patch(to: Shared.studio_path(socket, new_path, socket.assigns.dataset))}

      _ ->
        {:noreply, socket}
    end
  end

  @doc """
  Settle the receipt `select/2` wrote, by running the destination transition.

  This is the OTHER half of the navigation receipt (see `select/2`). It wraps
  the whole `handle_params` transition so the ONE navigation the user cannot
  see the result of — a drill into a destination they have never rendered —
  can never come back as silence.

  With no open receipt the transition runs bare: this is deliberately NOT a
  blanket rescue over `handle_params/3`.
  """
  def settle_pending_select(socket, transition) when is_function(transition, 1) do
    case socket.assigns[:pending_select] do
      nil ->
        transition.(socket)

      %{id: id} ->
        try do
          {:noreply, socket} = transition.(socket)
          {:noreply, assign(socket, pending_select: nil)}
        rescue
          error ->
            Logger.error(
              "studio select: destination #{inspect(id)} raised — " <>
                Exception.format(:error, error, __STACKTRACE__)
            )

            message = "Couldn't open \"#{id}\" — that view failed to load. Nothing was changed."

            # BOTH surfaces on purpose. The flash is the human notice; the
            # `nav_error` assign is the DOM binary the desk itself renders
            # (`studio-nav-error`, role="alert"), so the named state is part
            # of the LiveView's own diff — the flash lives in the layout and
            # a patch does not re-render it.
            {:noreply,
             socket
             |> assign(pending_select: nil, nav_error: message)
             |> put_flash(:error, message)}
        end
    end
  end

  # The desk's All fields tab sends "": no group, every field. The old
  # Studio falls through to the plain clause, as on main.
  def select_group(%{"group" => ""}, %{assigns: %{desk_base: base}} = socket)
      when is_binary(base),
      do: {:noreply, assign(socket, nav_group: nil)}

  def select_group(%{"group" => name}, socket) do
    {:noreply, assign(socket, nav_group: name)}
  end

  # After a save in the desk: a chosen group whose tab is no longer drawn
  # (its fields all hidden now) is forgotten, so the form stays on All fields
  # when one of them shows again (`Desk.FieldGroups.settle/1`).
  def settle_group({:noreply, socket}),
    do: {:noreply, BarkparkWeb.Studio.Desk.FieldGroups.settle(socket)}

  def settle_group(other), do: other

  def select_desk(%{"desk" => name}, socket) do
    desk = if name == "" or name == socket.assigns[:nav_desk], do: nil, else: name

    {:noreply,
     push_patch(socket,
       to: Shared.studio_path(socket, socket.assigns.nav_path, socket.assigns.dataset, desk: desk)
     )}
  end

  # ONE REFUSAL SENTENCE FOR NOT-FOUND AND REFUSED, ON PURPOSE
  # (task-1829c2e22b31b2d6). `slug` is a client-supplied phx-value, so any
  # signed-in principal can forge this event with guessed slugs. When the
  # missing slug answered with nothing and the unreachable one with "You do
  # not have access to that workspace", the difference told the principal
  # which guessed slugs EXIST in other tenants — the existence oracle
  # `Handlers.Shares.target_workspace_admits?/2` refuses and
  # `StudioChrome.open_scope/2` closed (task-e6e0fd116d810b69). Both arms now
  # answer `@switch_workspace_refusal`, which names both possibilities and
  # never says which one it was.
  #
  # Why SPEAK rather than make both silent: #19933 took the outcome word away
  # from the press-answer hook (an evidence-free press now clears the region)
  # and gave it to the server, so a mute refusal leaves the person guessing —
  # that is the defect #19933 fixed. The refusal keeps speaking; it just no
  # longer speaks differently from not-found.
  #
  # NOT closed here: timing. The not-found arm runs one query, the refused arm
  # two (the membership lookup). That difference sits under a websocket round
  # trip and a LiveView render; equalising it is a separate decision, not part
  # of this user-visible fix.
  #
  # The "no projects yet" arm below keeps its own words: it is reachable only
  # AFTER the reachability gate, by a principal the menu already shows that
  # workspace to, so it reveals nothing about other tenants.
  #
  # Pinned by studio_live_switch_workspace_oracle_test.exs.
  def switch_workspace(%{"workspace" => slug}, socket) do
    # A slug the database refuses as text (a NUL) names no workspace: the
    # same refusal, without the read.
    case text_slug?(slug) && Tenancy.get_workspace_by_slug(slug) do
      false ->
        {:noreply, refuse_workspace_switch(socket)}

      nil ->
        {:noreply, refuse_workspace_switch(socket)}

      workspace ->
        cond do
          not Shared.can_reach_workspace?(socket, workspace) ->
            {:noreply, refuse_workspace_switch(socket)}

          is_nil(Shared.initial_project(workspace)) ->
            {:noreply,
             put_flash(
               socket,
               :error,
               gettext("Workspace has no projects yet — create one first")
             )}

          true ->
            project = Shared.initial_project(workspace)

            {:noreply,
             socket
             |> assign(current_workspace: workspace, current_project: project)
             |> Shared.sync_scope_prefix()
             |> Shared.rescope_dataset_for_project(project)}
        end
    end
  end

  defp refuse_workspace_switch(socket),
    do: put_flash(socket, :error, @switch_workspace_refusal)

  defp text_slug?(slug), do: is_binary(slug) and Text.text?(slug)

  def switch_project(%{"project" => slug}, socket) do
    ws = socket.assigns[:current_workspace]

    with %{} = ws <- ws,
         true <- Shared.can_reach_workspace?(socket, ws),
         true <- text_slug?(slug),
         %{} = project <- Tenancy.get_project(ws.slug, slug) do
      {:noreply,
       socket
       |> assign(current_project: project)
       |> Shared.sync_scope_prefix()
       |> Shared.rescope_dataset_for_project(project)}
    else
      _ -> {:noreply, socket}
    end
  end

  def switch_dataset(%{"dataset" => slug}, socket) do
    project = socket.assigns[:current_project]

    cond do
      not is_binary(slug) or slug == "" ->
        {:noreply, socket}

      slug == socket.assigns[:dataset] ->
        {:noreply, socket}

      Shared.project_has_dataset?(project, slug) ->
        {:noreply, push_patch(socket, to: Shared.studio_path(socket, [], slug))}

      true ->
        {:noreply, socket}
    end
  end

  def toggle_create(%{"target" => target}, socket)
      when target in ["workspace", "project"] do
    next = if socket.assigns[:create_open] == target, do: nil, else: target
    {:noreply, assign(socket, create_open: next)}
  end

  def toggle_create(_params, socket), do: {:noreply, socket}

  # BOTH create affordances decide on the SAME principal the scope menu itself
  # is built from (`ScopeResolver.principal_from_assigns/1`: a token, else the
  # account session's %User{}, else nil) — not on `:api_token` alone. This is
  # the StudioLive half of the #16012 fix: `StudioChrome.chrome_fallback/3`
  # only runs on NON-StudioLive views, so on the MAIN Studio surface these
  # handlers still told a signed-in account session "Sign in to create a
  # workspace". The message was false and the affordance dead.
  #
  # The authority is REUSED, never invented: `create_workspace_with_owner/2`
  # already has a `%User{}` head that writes a `principal_type: "user"` owner
  # membership. Only a `nil` principal — a genuinely anonymous / public-demo
  # session — still gets "Sign in", and for that one it is TRUE.
  #
  # On StudioLive `Caps.gate/3` classifies `create-workspace` and
  # `create-project` as `:write` and halts a principal-carrying socket that may
  # write nothing with "You don't have access to do that." — an honest sentence
  # that never claims the person is signed out. It passes on either seat of a
  # token+account socket.
  # Both creates ask the acting principal for its own write seat below, as the
  # chrome does.
  #
  # A dataset-bound token makes no workspace and no project
  # (`ApiToken.dataset_bound?/1`). The gate asks only for write, so that is
  # asked here, as the chrome copy does. The chrome owns the sentence.
  def create_workspace(%{"name" => name}, socket) do
    principal = principal(socket)

    cond do
      is_nil(principal) ->
        {:noreply, put_flash(socket, :error, gettext("Sign in to create a workspace"))}

      ApiToken.dataset_bound?(principal) ->
        {:noreply, StudioChrome.refuse_bound_create(socket)}

      # `Caps` passes when either seat of a token+account socket writes, but
      # the owner bound below is the principal above, the token first. So the
      # owner is asked the rule REST and the chrome ask: a read token behind a
      # writing account owned the new workspace (task-d40804433c63ffa4).
      not Tenancy.Auth.may_create_workspace?(
        fresh(principal),
        id_of(socket.assigns[:current_workspace])
      ) ->
        {:noreply, StudioChrome.refuse_unseated_create(socket)}

      # A suspended workspace creates no other (task-ca975477b8ca8a67), nor does
      # a token whose home is suspended (task-3e88aa09df6a3b81); QuotaGate lets
      # `create-workspace` through, since it changes no document here.
      StudioChrome.suspended_create?(principal, socket.assigns[:current_workspace]) ->
        {:noreply, StudioChrome.refuse_suspended_create(socket)}

      true ->
        case Tenancy.create_workspace_with_owner(%{name: name}, principal) do
          {:ok, workspace} ->
            project = Shared.initial_project(workspace)

            {:noreply,
             socket
             |> assign(
               create_open: nil,
               current_workspace: workspace,
               current_project: project,
               # Close the scope menu: its columns were built BEFORE the create
               # (StudioChrome.open_scope_menu/1) and would go on listing the old
               # scope, highlighted, beside a title that already names the new
               # one. The next open rebuilds them fresh.
               scope_menu: nil
             )
             |> Shared.sync_scope_prefix()
             |> put_flash(:info, gettext("Workspace created"))
             |> Shared.rescope_dataset_for_project(project)}

          {:error, changeset} ->
            {:noreply, put_flash(socket, :error, Shared.create_error(changeset, "workspace"))}
        end
    end
  end

  def create_workspace(_params, socket), do: {:noreply, socket}

  defp id_of(%{id: id}), do: id
  defp id_of(_), do: nil

  # The rule is asked of the token row as it is now, as `Caps` and the chrome
  # read it; a revoked token reads as nil and is refused.
  defp fresh(%ApiToken{} = token), do: Caps.fresh_api_token(token)
  defp fresh(principal), do: principal

  def create_project(%{"name" => name}, socket) do
    ws = socket.assigns[:current_workspace]
    user = socket.assigns[:current_user]

    cond do
      is_nil(principal(socket)) ->
        {:noreply, put_flash(socket, :error, gettext("Sign in to create a project"))}

      is_nil(ws) ->
        {:noreply, socket}

      ApiToken.dataset_bound?(principal(socket)) ->
        {:noreply, StudioChrome.refuse_bound_create(socket)}

      # The same seat question as the chrome.
      refusal = StudioChrome.project_create_refusal(fresh(principal(socket)), user, ws) ->
        {:noreply, put_flash(socket, :error, refusal)}

      true ->
        case Tenancy.create_project_with_dataset(ws, %{name: name}) do
          {:ok, created} ->
            project = Tenancy.get_project_by_id(created.id) || created

            {:noreply,
             socket
             |> assign(
               create_open: nil,
               current_project: project,
               # Stranger walk (2026-09-30): after "Project created" the menu
               # stayed open with its PRE-create columns — the new project absent
               # and "Default Project" still highlighted, under a title that said
               # "Nytt prosjekt Æøå". Close it; the next open lists the new one.
               scope_menu: nil
             )
             |> Shared.sync_scope_prefix()
             |> put_flash(:info, gettext("Project created"))
             |> Shared.rescope_dataset_for_project(project)}

          {:error, changeset} ->
            {:noreply, put_flash(socket, :error, Shared.create_error(changeset, "project"))}
        end
    end
  end

  def create_project(_params, socket), do: {:noreply, socket}

  # Who is asking, by the ONE precedence rule the flat->scoped funnel and the
  # scope menu already share. Never re-encoded here (two copies of "token wins
  # over user" drift, and a create gate that disagrees with the menu that
  # rendered it is #34 all over again).
  defp principal(socket), do: ScopeResolver.principal_from_assigns(socket.assigns)

  # Activating the collapsed strip DESTROYS it (the <button> is replaced by the
  # expanded <div>), so the browser drops focus to <body> — measured live on the
  # authenticated desk, charter D79. `:focus_pane_idx` marks the pane this
  # navigation just re-opened; the shell renders `phx-mounted={JS.focus()}` on
  # that pane alone, so focus lands where the strip said it would. Drilling
  # (`select/2`) and a width-bucket flip both clear it, so the mark is spent on
  # the navigation that set it and never re-fires on an unrelated re-render.
  def expand_pane(%{"idx" => idx_str}, socket) do
    case Integer.parse(idx_str) do
      {idx, ""} when idx >= 0 ->
        # Pane `idx`'s own address, as select/2 uses it (#35b): on a
        # `/<type>/<id>` path the pane stack is longer than the URL, and a
        # slice of the raw URL by index sent the type-list crumb back to the
        # document it was on.
        new_path =
          case Enum.at(socket.assigns[:panes] || [], idx) do
            %{path: path} when is_list(path) -> path
            _ -> Enum.take(socket.assigns.nav_path, idx)
          end

        {:noreply,
         socket
         |> assign(focus_pane_idx: idx, focus_doc_on_open: false)
         |> push_patch(to: Shared.studio_path(socket, new_path, socket.assigns.dataset))}

      _ ->
        {:noreply, socket}
    end
  end
end
