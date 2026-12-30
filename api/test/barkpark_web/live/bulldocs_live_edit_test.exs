defmodule BarkparkWeb.BulldocsLiveEditTest do
  @moduledoc """
  Edit-on-the-link slice 2 (task-633d25cac4262afc, epic task-a19eeb215f653529):
  the paper reader offers an Edit toggle to a viewer slice 1 graded
  `can_edit?`, mounts the EXISTING Studio Beta block editor over the same paper
  surface, and routes every edit through the ONE op path.

  Acceptance criteria proved here:

    1. With `can_edit?` TRUE, editing a paragraph on `/papers/<slug>` persists
       through `apply_paper_block_op(s)` and a second ANONYMOUS tab sees the
       change live (no reload — the reader's existing `{:paper_block, …}`
       subscription carries it).
    2. With `can_edit?` FALSE, every `paper-*` edit event is refused
       SERVER-SIDE and no editor markup is rendered.

  The refusal is proved on the two shapes a denied viewer really has: fully
  anonymous, and an identified-but-read-only api token. Both are refused by the
  SAME gate (`BulldocsLive.Edit.attach_gate/1`, keyed on `:can_edit?` and
  nothing else) with the SAME copy.

  `async: false` — the Default scope and the tag registry are process-global,
  and the two-tab case needs the shared sandbox.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Barkpark.TenancyFixtures

  alias Barkpark.{Auth, Content}
  alias Barkpark.Sharing.Links
  alias BarkparkWeb.BulldocsLive
  alias BarkparkWeb.BulldocsLive.Edit

  @dataset "production"

  # Every MVP editor event the reader wires, with a payload that WOULD write if
  # it reached the handler. Each is pushed at a denied socket below.
  @denied_probes [
    {"paper-toggle-edit", %{}},
    {"paper-op",
     %{
       "op" => "patch-block",
       "id" => "b-body",
       "patch" => %{"content" => [%{"type" => "text", "value" => "hijacked"}]}
     }},
    {"paper-ops",
     %{
       "ops" => [
         %{
           "op" => "patch-block",
           "id" => "b-body",
           "patch" => %{"content" => [%{"type" => "text", "value" => "hijacked"}]}
         }
       ]
     }},
    {"paper-edit-block", %{"block_id" => "b-body", "text" => "hijacked"}},
    {"paper-block-autosave", %{"block_id" => "b-body", "text" => "hijacked"}},
    {"paper-add-block", %{"block-type" => "paragraph"}},
    {"paper-delete-block", %{"id" => "b-extra"}},
    {"paper-move-block", %{"id" => "b-extra", "dir" => "up"}},
    {"paper-move-block-to", %{"id" => "b-extra", "after-id" => "b-head"}}
  ]

  setup %{conn: conn} do
    previous_canvas = System.get_env("BARKPARK_PAPER_CANVAS")
    System.put_env("BARKPARK_PAPER_CANVAS", "1")

    on_exit(fn ->
      if previous_canvas,
        do: System.put_env("BARKPARK_PAPER_CANVAS", previous_canvas),
        else: System.delete_env("BARKPARK_PAPER_CANVAS")
    end)

    {default_ws, default_proj} = ensure_default_scope!()
    slug = "eol-edit-#{System.unique_integer([:positive])}"
    seed_block_paper!(slug)

    %{conn: conn, slug: slug, default_ws: default_ws, default_proj: default_proj}
  end

  # A BLOCK paper (not body_html): the editor edits blocks, so the fixture must
  # carry them. Three blocks so a delete never trips the hollow-result ratchet.
  defp seed_block_paper!(slug) do
    {:ok, paper} =
      Content.upsert_paper(
        Barkpark.LabelFixtures.paper_attrs(%{
          "slug" => slug,
          "title" => "Edit on the link probe",
          "blocks" => [
            %{
              "id" => "b-head",
              "type" => "heading",
              "text" => "Edit on the link probe",
              "level" => 1
            },
            %{
              "id" => "b-body",
              "type" => "paragraph",
              "content" => [%{"type" => "text", "value" => "Original body text"}]
            },
            %{
              "id" => "b-extra",
              "type" => "paragraph",
              "content" => [%{"type" => "text", "value" => "Spare block"}]
            }
          ]
        })
      )

    paper
  end

  # A paper whose originating doc is a /specs/ doc: it declares create-plan + grill.
  defp seed_spec_paper! do
    slug = "eol-spec-#{System.unique_integer([:positive])}"

    {:ok, _} =
      Content.upsert_paper(
        Barkpark.LabelFixtures.paper_attrs(%{
          "slug" => slug,
          "source_doc" => "/specs/eol-action.md",
          "blocks" => [
            %{
              "id" => "s1",
              "type" => "paragraph",
              "content" => [%{"type" => "text", "value" => "Spec"}]
            }
          ]
        })
      )

    slug
  end

  defp action_events(slug) do
    slug
    |> Barkpark.Plugins.Bulldocs.Events.list_for_paper()
    |> Enum.map(& &1.event_type)
    |> Enum.filter(&String.starts_with?(&1, "action:"))
  end

  defp assigns_of(view), do: :sys.get_state(view.pid).socket.assigns
  defp socket_of(view), do: :sys.get_state(view.pid).socket

  defp flash_of(view), do: assigns_of(view).flash || %{}

  defp stored_blocks(slug) do
    case Content.get_public_paper(slug, @dataset) do
      %{content: %{"blocks" => blocks}} -> blocks
      _ -> nil
    end
  end

  defp block_text(slug, id) do
    slug
    |> stored_blocks()
    |> Enum.find(&(Map.get(&1, "id") == id))
    |> case do
      %{"content" => [%{"value" => value} | _]} -> value
      other -> other
    end
  end

  defp as_token(conn, raw), do: Plug.Test.init_test_session(conn, %{"api_token" => raw})

  defp writer_conn(conn) do
    raw = "eol-writer-#{System.unique_integer([:positive])}"

    {:ok, _token} =
      Auth.create_token(
        raw,
        "eol writer",
        @dataset,
        ["read", "write", "publish"],
        Barkpark.TenancyFixtures.default_workspace_id!()
      )

    as_token(conn, raw)
  end

  # The reader converges through PubSub, not through the caller's return value —
  # poll the rendered DOM briefly rather than assuming a delivery order.
  defp eventually_renders(view, needle, tries \\ 20) do
    html = render(view)

    cond do
      html =~ needle -> html
      tries <= 0 -> flunk("never rendered #{inspect(needle)}; last render:\n#{html}")
      true -> eventually_renders(view, needle, tries - 1)
    end
  end

  test "a reconnect resumes only this writable Paper's existing editing mode", %{
    conn: conn,
    slug: slug
  } do
    before = stored_blocks(slug)

    conn =
      conn
      |> writer_conn()
      |> put_connect_params(%{"paper_editing_key" => "#{@dataset}:paper:#{slug}"})

    {:ok, view, _html} = live(conn, "/papers/#{slug}")
    assert assigns_of(view).editing?
    assert has_element?(view, "#paper-edit-toggle[data-editing=true]")
    assert stored_blocks(slug) == before
  end

  test "reconnect mode hints cannot grant edit authority or target another Paper", %{
    conn: conn,
    slug: slug
  } do
    for {session, key} <- [
          {conn, "#{@dataset}:paper:#{slug}"},
          {writer_conn(conn), "#{@dataset}:paper:other"}
        ] do
      {:ok, view, _html} =
        live(put_connect_params(session, %{"paper_editing_key" => key}), "/papers/#{slug}")

      refute assigns_of(view).editing?
    end
  end

  test "authenticated leases resume ownership and pending exact-once replay unfreezes it", %{
    conn: conn,
    slug: slug
  } do
    writer = writer_conn(conn)
    {:ok, first, _html} = live(writer, "/papers/#{slug}")
    render_click(first, "paper-toggle-edit", %{})

    original_rev = assigns_of(first).paper_rev

    first_payload = %{
      "request_id" => Ecto.UUID.generate(),
      "if_rev" => original_rev,
      "container_kind" => "document",
      "container_run_ids" => ["b-head", "b-body", "b-extra"],
      "ops" => [
        %{
          "op" => "append-block",
          "block" => %{
            "id" => "first-reconnect-table",
            "type" => "table",
            "head" => [[], []],
            "rows" => [[[], []]]
          }
        }
      ]
    }

    render_hook(first, "paper-ops", first_payload)
    leases = assigns_of(first).paper_canvas_lease_tokens |> Map.values()
    assert length(leases) == 1
    persisted_rev = assigns_of(first).paper_rev
    assert persisted_rev == original_rev + 1

    reconnect = %{
      "paper_editing_key" => "#{@dataset}:paper:#{slug}",
      "paper_canvas_lease_key" => "#{@dataset}:paper:#{slug}",
      "paper_canvas_leases" => leases,
      "paper_canvas_lease_pending" => true
    }

    {:ok, resumed, html} = live(put_connect_params(writer, reconnect), "/papers/#{slug}")

    assert assigns_of(resumed).editing?,
           inspect(
             Map.take(assigns_of(resumed), [
               :editing?,
               :can_edit?,
               :paper_canvas_resume_status,
               :paper_canvas_resume_attempt,
               :paper_canvas_resume_halt,
               :paper_canvas_retained
             ]),
             pretty: true
           )

    assert assigns_of(resumed).paper_canvas_resume_status == :pending

    assert MapSet.member?(
             assigns_of(resumed).paper_canvas_retained.owners.document,
             "first-reconnect-table"
           )

    assert html =~ ~s(data-paper-canvas-resume-state="pending")
    assert html =~ ~s(inert)

    pending_payload = %{
      "request_id" => Ecto.UUID.generate(),
      "if_rev" => persisted_rev,
      "container_kind" => "document",
      "container_run_ids" => [
        "b-head",
        "b-body",
        "b-extra",
        "first-reconnect-table"
      ],
      "ops" => [
        %{
          "op" => "append-block",
          "block" => %{
            "id" => "pending-reconnect-table",
            "type" => "table",
            "head" => [[], []],
            "rows" => [[[], []]]
          }
        }
      ]
    }

    render_hook(resumed, "paper-ops", pending_payload)

    assert assigns_of(resumed).paper_canvas_resume_status == :resumed
    refute render(resumed) =~ ~s(data-paper-canvas-resume-halt="true")
    assert assigns_of(resumed).paper_rev == persisted_rev + 1
    assert length(Map.values(assigns_of(resumed).paper_canvas_lease_tokens)) == 2

    render_hook(resumed, "paper-ops", pending_payload)
    assert assigns_of(resumed).paper_rev == persisted_rev + 1
  end

  test "a committed insertion whose reply and echo were lost replays once, then editing continues and View opens",
       %{conn: conn, slug: slug} do
    writer = writer_conn(conn)
    {:ok, first, _html} = live(writer, "/papers/#{slug}")
    render_click(first, "paper-toggle-edit", %{})
    original_rev = assigns_of(first).paper_rev
    request_id = Ecto.UUID.generate()

    committed_payload = %{
      "request_id" => request_id,
      "if_rev" => original_rev,
      "container_kind" => "document",
      "container_run_ids" => ["b-head", "b-body", "b-extra"],
      "ops" => [
        %{
          "op" => "append-block",
          "block" => %{
            "id" => "lost-reply-table",
            "type" => "table",
            "head" => [[], []],
            "rows" => [[[], []]]
          }
        }
      ]
    }

    # The write commits; the browser never reads this reply, its leases, or the
    # echo, because the socket drops before they arrive.
    render_hook(first, "paper-ops", committed_payload)
    committed_rev = original_rev + 1
    assert assigns_of(first).paper_rev == committed_rev
    committed_blocks = stored_blocks(slug)
    assert Enum.count(committed_blocks, &(&1["id"] == "lost-reply-table")) == 1

    # A fresh LiveView process: the browser held no lease, only a pending batch.
    reconnect = %{
      "paper_editing_key" => "#{@dataset}:paper:#{slug}",
      "paper_canvas_lease_key" => "#{@dataset}:paper:#{slug}",
      "paper_canvas_leases" => [],
      "paper_canvas_lease_pending" => true
    }

    {:ok, resumed, html} = live(put_connect_params(writer, reconnect), "/papers/#{slug}")
    assert assigns_of(resumed).editing?
    assert assigns_of(resumed).paper_canvas_resume_status == :pending
    assert html =~ ~s(data-paper-canvas-resume-state="pending")

    # The exact retry (stale if_rev included) replays the original receipt.
    render_hook(resumed, "paper-ops", committed_payload)

    assert_reply(resumed, %{
      saved: true,
      request_id: ^request_id,
      replayed: true,
      rev: ^committed_rev
    })

    assert stored_blocks(slug) == committed_blocks
    assert assigns_of(resumed).paper_rev == committed_rev
    assert assigns_of(resumed).paper_canvas_resume_status == :resumed
    refute render(resumed) =~ ~s(data-paper-canvas-resume-halt="true")

    # Editing typed while offline follows as its own batch on the replayed rev.
    continued_id = Ecto.UUID.generate()

    render_hook(resumed, "paper-ops", %{
      "request_id" => continued_id,
      "if_rev" => committed_rev,
      "ops" => [
        %{
          "op" => "patch-block",
          "id" => "b-body",
          "patch" => %{"content" => [%{"type" => "text", "value" => "Typed after disconnect"}]}
        }
      ]
    })

    assert_reply(resumed, %{saved: true, request_id: ^continued_id, replayed: false})
    assert assigns_of(resumed).paper_rev == committed_rev + 1
    after_edit = stored_blocks(slug)
    assert Enum.count(after_edit, &(&1["id"] == "lost-reply-table")) == 1

    assert [%{"content" => [%{"value" => "Typed after disconnect"}]}] =
             Enum.filter(after_edit, &(&1["id"] == "b-body"))

    # Back to View on the same process: no remount, no refresh.
    render_click(resumed, "paper-toggle-edit", %{})
    refute assigns_of(resumed).editing?
    assert Process.alive?(resumed.pid)
  end

  describe "criterion 2 — anonymous: no editor markup, every edit event refused" do
    test "the anonymous render carries neither the toggle nor the editor", %{
      conn: conn,
      slug: slug
    } do
      {:ok, view, html} = live(conn, "/papers/#{slug}")

      assert html =~ "Original body text"
      assert assigns_of(view).can_edit? == false

      refute html =~ "studio-paper-block-editor"
      refute html =~ ~s(id="paper-edit-toggle")
      refute html =~ "paper-toggle-edit"
      # `bp-paper-editor` is a CLASS the shared paper-surface stylesheet always
      # embeds, so assert on the editor's own container id instead.
      refute html =~ ~s(id="paper-editor-#{slug}")
    end

    test "every MVP paper-* event is refused server-side and writes nothing", %{
      conn: conn,
      slug: slug
    } do
      {:ok, view, _html} = live(conn, "/papers/#{slug}")

      before = stored_blocks(slug)

      for {event, params} <- @denied_probes do
        render_hook(view, event, params)

        assert flash_of(view)["error"] == Edit.denial(),
               "#{event} was not refused"

        assert stored_blocks(slug) == before, "#{event} wrote to the paper"
      end

      # The toggle never flipped, so the editor never rendered.
      assert assigns_of(view).editing? == false
      refute render(view) =~ "studio-paper-block-editor"
    end

    test "the whole gated roster (incl. the events the reader does not wire) is refused",
         %{conn: conn, slug: slug} do
      {:ok, view, _html} = live(conn, "/papers/#{slug}")

      for event <- Edit.edit_events() do
        render_hook(view, event, %{})

        assert flash_of(view)["error"] == Edit.denial(), "#{event} was not refused"
      end
    end

    test "a crafted nested-component paper_op message is refused by the write seam", %{
      conn: conn,
      slug: slug
    } do
      {:ok, view, _html} = live(conn, "/papers/#{slug}")

      send(view.pid, {
        :paper_op,
        %{
          "op" => "patch-block",
          "id" => "b-body",
          "patch" => %{"content" => [%{"type" => "text", "value" => "hijacked"}]}
        }
      })

      render(view)
      assert flash_of(view)["error"] == Edit.denial()
      assert block_text(slug, "b-body") == "Original body text"
    end

    test "the reader's socket-local events keep working — the gate is not a blanket paper-* block",
         %{conn: conn, slug: slug} do
      {:ok, view, _html} = live(conn, "/papers/#{slug}")

      render_hook(view, "rail-select", %{"event-id" => "some-event"})
      assert assigns_of(view).selected_event_id == "some-event"
      refute flash_of(view)["error"]

      render_hook(view, "close-diff", %{})
      assert assigns_of(view).diff_open == false
      refute flash_of(view)["error"]
    end

    # Ruling arpss-bulldocs-anon-paper-event-write-ruling (2026-09-10):
    # `paper-action` used to run on THIS anonymous socket (it acked the click
    # and wrote a paper_events row). It no longer does. It is still not an
    # @edit_events member — the second, weaker gate catches it, with its own
    # copy — which is exactly why the two arms are asserted separately.
    test "paper-action is refused on an anonymous socket, with the anon copy",
         %{conn: conn, slug: slug} do
      {:ok, view, _html} = live(conn, "/papers/#{slug}")

      render_hook(view, "paper-action", %{"action" => "grill"})

      assert assigns_of(view).last_action == nil
      assert flash_of(view)["error"] == Edit.anon_denial()
      refute flash_of(view)["error"] == Edit.denial()
      assert Process.alive?(view.pid)
    end

    # The weaker gate, proved weaker: a READ-only token cannot edit, but it is
    # a principal, so the reader's own control runs for it.
    test "paper-action runs for a read-only token — a principal, not a writer",
         %{conn: conn} do
      slug = seed_spec_paper!()
      raw = "eol-action-reader-#{System.unique_integer([:positive])}"

      {:ok, _token} =
        Auth.create_token(
          raw,
          "eol action reader",
          @dataset,
          ["read"]
        )

      {:ok, view, _html} = live(as_token(conn, raw), "/papers/#{slug}")

      assert assigns_of(view).can_edit? == false
      render_hook(view, "paper-action", %{"action" => "grill"})

      assert assigns_of(view).last_action == "Grill the spec"
      refute flash_of(view)["error"]
      assert ["action:grill"] == action_events(slug)
    end

    # Owner ruling #30 Q6 (2026-10-03): a reader request is a signed-in act. A
    # share viewer arrives with no user and no token (`%{kind: :share}`), and
    # used to pass `principal?/1`, so a read-only link could post intents the
    # orchestrator acts on. It now gets the anonymous refusal and writes no row.
    for access <- ["read", "edit"] do
      @access access
      test "paper-action and simplify-request are refused on a #{access} item-share link",
           %{conn: conn, default_ws: ws, default_proj: proj} do
        slug = seed_spec_paper!()

        {:ok, {raw, _link}} =
          Links.create(%{
            workspace_id: ws.id,
            project_id: proj.id,
            dataset: @dataset,
            kind: "doc",
            ref_type: "paper",
            ref_id: slug,
            access: @access
          })

        {:ok, view, _html} =
          live(conn, "/w/#{ws.slug}/p/#{proj.slug}/papers/#{slug}?share=#{raw}")

        assert %{kind: :share} = assigns_of(view).viewer

        render_hook(view, "paper-action", %{"action" => "grill"})
        assert assigns_of(view).last_action == nil
        assert flash_of(view)["error"] == Edit.anon_denial()
        assert action_events(slug) == []

        render_hook(view, "simplify-request", %{})
        assert assigns_of(view).pending_simplify == nil
        assert Process.alive?(view.pid)
      end
    end

    # Only a key the paper DECLARES (its source_doc's button set) becomes an
    # intent: the orchestrator acts on `action:<key>` rows (r2-lane-b paper
    # write-path audit, 2026-09-30).
    test "paper-action with a key the paper does not declare records nothing",
         %{conn: conn, slug: plain_slug} do
      spec_slug = seed_spec_paper!()
      raw = "eol-action-undeclared-#{System.unique_integer([:positive])}"
      {:ok, _token} = Auth.create_token(raw, "eol action undeclared", @dataset, ["read"])

      {:ok, view, _html} = live(as_token(conn, raw), "/papers/#{spec_slug}")
      render_hook(view, "paper-action", %{"action" => "deploy-prod<script>"})
      assert assigns_of(view).last_action == nil
      assert action_events(spec_slug) == []

      {:ok, plain, _html} = live(as_token(conn, raw), "/papers/#{plain_slug}")
      render_hook(plain, "paper-action", %{"action" => "grill"})
      assert assigns_of(plain).last_action == nil
      assert action_events(plain_slug) == []
    end
  end

  describe "criterion 2 — a read-only token is identified but refused identically" do
    test "no toggle, and every MVP event is refused", %{conn: conn, slug: slug} do
      raw = "eol-reader-#{System.unique_integer([:positive])}"

      {:ok, _token} =
        Auth.create_token(
          raw,
          "eol reader",
          @dataset,
          ["read"]
        )

      {:ok, view, html} = live(as_token(conn, raw), "/papers/#{slug}")

      assert %{kind: :token} = assigns_of(view).viewer
      assert assigns_of(view).can_edit? == false
      refute html =~ ~s(id="paper-edit-toggle")

      before = stored_blocks(slug)

      for {event, params} <- @denied_probes do
        render_hook(view, event, params)

        assert flash_of(view)["error"] == Edit.denial(), "#{event} was not refused"
        assert stored_blocks(slug) == before, "#{event} wrote to the paper"
      end

      refute render(view) =~ "studio-paper-block-editor"
    end

    test "a forged correlated component message acknowledges refusal as unsaved", %{
      conn: conn,
      slug: slug
    } do
      raw = "eol-reader-field-#{System.unique_integer([:positive])}"

      {:ok, _token} =
        Auth.create_token(
          raw,
          "eol field reader",
          @dataset,
          ["read"]
        )

      {:ok, view, _html} = live(as_token(conn, raw), "/papers/#{slug}")
      before = stored_blocks(slug)

      send(view.pid, {
        :paper_op,
        %{
          "op" => "patch-block",
          "id" => "b-body",
          "patch" => %{"content" => [%{"type" => "text", "value" => "Denied"}]}
        },
        "denied-field-request"
      })

      assert_push_event(view, "bp:paper-field-save-result", %{
        request_id: "denied-field-request",
        saved: false
      })

      assert stored_blocks(slug) == before
      assert flash_of(view)["error"] == Edit.denial()
    end
  end

  describe "item-share confinement" do
    test "canvas autocomplete never widens a one-paper share into dataset discovery" do
      socket = %Phoenix.LiveView.Socket{
        assigns: %{
          viewer: %{kind: :user, id: "signed-in-outsider"},
          paper_share_grant: %{grant: :item}
        }
      }

      assert {:reply, %{results: []}, ^socket} =
               BulldocsLive.handle_event("paper-wikilink-search", %{"query" => "secret"}, socket)

      assert {:reply, %{results: []}, ^socket} =
               BulldocsLive.handle_event("paper-tag-search", %{"query" => "secret"}, socket)
    end
  end

  describe "criterion 1 — a member holding write and publish edits on the link" do
    test "the toggle renders, and it mounts the Studio Beta block editor", %{
      conn: conn,
      slug: slug
    } do
      {:ok, view, html} = live(writer_conn(conn), "/papers/#{slug}")

      assert assigns_of(view).can_edit? == true
      assert html =~ ~s(id="paper-edit-toggle")
      assert html =~ ~s(phx-hook="BarkparkPaperEditToggle")
      assert html =~ ~s(data-editing="false")
      assert toggle_label(html) == "Edit"
      refute html =~ "studio-paper-block-editor"

      editing = render_click(view, "paper-toggle-edit", %{})

      assert editing =~ ~s(data-test-id="studio-paper-block-editor")
      assert editing =~ ~s(id="paper-editor-#{slug}")
      assert editing =~ ~s(data-paper-doc-key="#{@dataset}:paper:#{slug}")
      assert editing =~ ~s(data-paper-rev="#{assigns_of(view).paper_rev}")
      assert editing =~ ~s(data-test-id="paper-canvas-run")
      assert editing =~ ~s(<bp-paper-canvas)
      assert editing =~ ~s(data-canvas-picker-browse="true")
      assert editing =~ ~s(data-editing="true")
      assert assigns_of(view).editing? == true
      # The toggle now reads View.
      assert toggle_label(editing) == "View"

      # Toggling back restores the reader article, editor gone.
      viewing = render_click(view, "paper-toggle-edit", %{})
      refute viewing =~ "studio-paper-block-editor"
      assert viewing =~ "Original body text"
      assert assigns_of(view).editing? == false
    end

    test "the scoped reader carries its workspace and project prefix into the canvas", %{
      conn: conn,
      slug: slug,
      default_ws: ws,
      default_proj: proj
    } do
      {:ok, view, _html} =
        live(writer_conn(conn), "/w/#{ws.slug}/p/#{proj.slug}/papers/#{slug}")

      editing = render_click(view, "paper-toggle-edit", %{})

      assert editing =~ ~s(data-canvas-scope-prefix="/w/#{ws.slug}/p/#{proj.slug}")
      assert editing =~ ~s(data-canvas-picker-browse="true")
    end

    test "a paper-op patch-block on a paragraph persists AND a second anonymous tab sees it live",
         %{conn: conn, slug: slug} do
      {:ok, editor, _html} = live(writer_conn(conn), "/papers/#{slug}")

      # A second, entirely ANONYMOUS reader already on the same URL.
      {:ok, reader, reader_html} = live(scoped_conn(), "/papers/#{slug}")
      assert reader_html =~ "Original body text"
      assert assigns_of(reader).can_edit? == false

      render_click(editor, "paper-toggle-edit", %{})

      render_hook(editor, "paper-op", %{
        "op" => "patch-block",
        "id" => "b-body",
        "if_rev" => assigns_of(editor).paper_rev,
        "patch" => %{"content" => [%{"type" => "text", "value" => "Edited on the link"}]}
      })

      # Persisted through the ONE op path.
      assert block_text(slug, "b-body") == "Edited on the link"
      assert assigns_of(editor).save_status == "Auto-saved"
      assert assigns_of(editor).paper_halt == nil
      refute flash_of(editor)["error"]

      # Re-derived editor buffer.
      assert Enum.find(assigns_of(editor).edit_blocks, &(&1["id"] == "b-body"))["content"] == [
               %{"type" => "text", "value" => "Edited on the link"}
             ]

      # And the anonymous tab converged without a remount.
      reader_pid = reader.pid
      assert eventually_renders(reader, "Edited on the link")
      assert reader.pid == reader_pid
      assert render(reader) =~ ~s(id="paper-sentinel")
    end

    test "a correlated component paper_op persists and acknowledges the exact save", %{
      conn: conn,
      slug: slug
    } do
      {:ok, view, _html} = live(writer_conn(conn), "/papers/#{slug}")
      render_click(view, "paper-toggle-edit", %{})
      request_id = Ecto.UUID.generate()

      send(view.pid, {
        :paper_op,
        %{
          "op" => "patch-block",
          "id" => "b-body",
          "if_rev" => assigns_of(view).paper_rev,
          "patch" => %{
            "content" => [%{"type" => "text", "value" => "Correlated field save"}]
          }
        },
        request_id
      })

      # Synchronize with the handler before asserting its asynchronously pushed reply.
      render(view)

      assert_push_event(view, "bp:paper-field-save-result", %{
        request_id: ^request_id,
        saved: true
      })

      assert block_text(slug, "b-body") == "Correlated field save"
      assert assigns_of(view).save_status == "Auto-saved"
      assert assigns_of(view).last_save_ok? == true
      refute flash_of(view)["error"]
    end

    test "two mounted editors reject stale writes and allow an explicit fresh rebase", %{
      conn: conn,
      slug: slug
    } do
      {:ok, first, _html} = live(writer_conn(conn), "/papers/#{slug}")
      {:ok, second, _html} = live(writer_conn(conn), "/papers/#{slug}")
      render_click(first, "paper-toggle-edit", %{})
      render_click(second, "paper-toggle-edit", %{})

      initial_rev = assigns_of(first).paper_rev
      assert assigns_of(second).paper_rev == initial_rev
      stale_socket = socket_of(second)
      first_request_id = Ecto.UUID.generate()
      stale_request_id = Ecto.UUID.generate()
      rebased_request_id = Ecto.UUID.generate()

      first_op = %{
        "op" => "patch-block",
        "id" => "b-body",
        "patch" => %{"content" => [%{"type" => "text", "value" => "First tab"}]},
        "request_id" => first_request_id,
        "if_rev" => initial_rev
      }

      assert {:reply, %{saved: true, rev: committed_rev}, _first_socket} =
               BulldocsLive.handle_event("paper-op", first_op, socket_of(first))

      stale_different_block = %{
        "op" => "patch-block",
        "id" => "b-extra",
        "patch" => %{"content" => [%{"type" => "text", "value" => "Stale tab"}]},
        "request_id" => stale_request_id,
        "if_rev" => initial_rev
      }

      assert {:reply,
              %{
                saved: false,
                request_id: ^stale_request_id,
                conflict: true,
                current_rev: ^committed_rev
              }, conflicted_socket} =
               BulldocsLive.handle_event("paper-op", stale_different_block, stale_socket)

      assert block_text(slug, "b-body") == "First tab"
      assert block_text(slug, "b-extra") == "Spare block"

      fresh_rebase = %{
        stale_different_block
        | "request_id" => rebased_request_id,
          "if_rev" => conflicted_socket.assigns.paper_rev
      }

      assert {:reply, %{saved: true, request_id: ^rebased_request_id}, _socket} =
               BulldocsLive.handle_event("paper-op", fresh_rebase, conflicted_socket)

      assert block_text(slug, "b-extra") == "Stale tab"
    end

    test "new table keeps one reader editor until leaving Edit releases session ownership", %{
      conn: conn,
      slug: slug
    } do
      {:ok, view, _} = live(writer_conn(conn), "/papers/#{slug}")
      render_click(view, "paper-toggle-edit", %{})
      request_id = Ecto.UUID.generate()

      render_hook(view, "paper-ops", %{
        "request_id" => request_id,
        "if_rev" => assigns_of(view).paper_rev,
        "container_kind" => "document",
        "container_run_ids" => ["b-head", "b-body", "b-extra"],
        "ops" => [
          %{
            "op" => "append-block",
            "block" => %{"id" => "new-table", "type" => "table", "rows" => [["Native"]]}
          }
        ]
      })

      assert_push_event(view, "bp:canvas-update", %{
        request_id: ^request_id,
        runs: [%{blocks: blocks}]
      })

      assert Enum.count(blocks, &(&1["id"] == "new-table")) == 1
      refute has_element?(view, ~s(bp-paper-editor[data-editor-mode="table"]))

      assert assigns_of(view).paper_canvas_retained.owners == %{
               document: MapSet.new(["new-table"])
             }

      saved = stored_blocks(slug)
      render_click(view, "paper-toggle-edit", %{})
      assert assigns_of(view).paper_canvas_retained == nil
      render_click(view, "paper-toggle-edit", %{})
      assert has_element?(view, ~s(bp-paper-editor[data-editor-mode="table"]))
      assert stored_blocks(slug) == saved
    end

    test "a new Table stays in its nested Section reader run after acknowledgement", %{
      conn: conn,
      slug: slug
    } do
      intro = %{"id" => "nested-intro", "type" => "paragraph", "text" => "Keep"}
      target = %{"id" => "nested-target", "type" => "paragraph", "text" => "/table"}

      assert {:ok, _} =
               Content.apply_paper_block_ops(
                 slug,
                 [
                   %{
                     "op" => "append-block",
                     "block" => %{
                       "id" => "nested-section",
                       "type" => "section",
                       "blocks" => [intro, target]
                     }
                   }
                 ],
                 @dataset
               )

      {:ok, view, _} = live(writer_conn(conn), "/papers/#{slug}")
      render_click(view, "paper-toggle-edit", %{})
      request_id = Ecto.UUID.generate()
      table = %{"id" => "nested-table", "type" => "table", "rows" => [["Native"]]}

      render_hook(view, "paper-ops", %{
        "request_id" => request_id,
        "if_rev" => assigns_of(view).paper_rev,
        "container_kind" => "section",
        "container_id" => "nested-section",
        "container_run_ids" => ["nested-intro", "nested-target"],
        "ops" => [%{"op" => "replace-block", "id" => "nested-target", "block" => table}]
      })

      assert_push_event(view, "bp:canvas-update", %{request_id: ^request_id, runs: runs})

      run_id =
        BarkparkWeb.Studio.StudioLive.PaperCanvas.section_run_slug(slug, "nested-section")
        |> BarkparkWeb.Studio.StudioLive.PaperCanvas.run_id(0)

      assert %{blocks: [^intro, %{"id" => "nested-table"}]} =
               Enum.find(runs, &(&1.run_id == run_id))

      refute has_element?(view, ~s(bp-paper-editor[data-editor-mode="table"]))

      assert assigns_of(view).paper_canvas_retained.owners == %{
               {:section, "nested-section"} => MapSet.new(["nested-table"])
             }
    end

    test "a paper-ops batch folds atomically through apply_paper_block_ops", %{
      conn: conn,
      slug: slug
    } do
      {:ok, view, _html} = live(writer_conn(conn), "/papers/#{slug}")
      render_click(view, "paper-toggle-edit", %{})

      render_hook(view, "paper-ops", %{
        "request_id" => Ecto.UUID.generate(),
        "if_rev" => assigns_of(view).paper_rev,
        "ops" => [
          %{
            "op" => "patch-block",
            "id" => "b-body",
            "patch" => %{"content" => [%{"type" => "text", "value" => "Batch body"}]}
          },
          %{
            "op" => "patch-block",
            "id" => "b-extra",
            "patch" => %{"content" => [%{"type" => "text", "value" => "Batch extra"}]}
          }
        ]
      })

      assert block_text(slug, "b-body") == "Batch body"
      assert block_text(slug, "b-extra") == "Batch extra"
      assert assigns_of(view).save_status == "Auto-saved"
      refute flash_of(view)["error"]

      assert_push_event(view, "bp:canvas-update", %{runs: runs})
      assert [%{run_id: run_id, blocks: echoed}] = runs
      assert run_id == "#{slug}-run-0"

      assert Enum.find(echoed, &(&1["id"] == "b-body"))["content"] == [
               %{"type" => "text", "value" => "Batch body"}
             ]

      {:ok, reloaded, _html} = live(writer_conn(conn), "/papers/#{slug}")
      reload_html = render_click(reloaded, "paper-toggle-edit", %{})
      assert reload_html =~ "Batch body"
      assert reload_html =~ ~s(data-test-id="paper-canvas-run")
    end

    test "an already connected anonymous reader keeps every block through repeated batch edits",
         %{
           conn: conn,
           slug: slug
         } do
      {:ok, editor, _html} = live(writer_conn(conn), "/papers/#{slug}")
      {:ok, reader, reader_html} = live(scoped_conn(), "/papers/#{slug}")
      reader_pid = reader.pid

      assert reader_html =~ "Original body text"
      assert reader_html =~ "Spare block"
      assert reader_html =~ "Edit on the link probe"
      assert assigns_of(reader).can_edit? == false

      render_click(editor, "paper-toggle-edit", %{})

      for {body, extra} <- [
            {"First batch body", "First batch extra"},
            {"Second batch body", "Second batch extra"}
          ] do
        render_hook(editor, "paper-ops", %{
          "request_id" => Ecto.UUID.generate(),
          "if_rev" => assigns_of(editor).paper_rev,
          "ops" => [
            %{
              "op" => "patch-block",
              "id" => "b-body",
              "patch" => %{"content" => [%{"type" => "text", "value" => body}]}
            },
            %{
              "op" => "patch-block",
              "id" => "b-extra",
              "patch" => %{"content" => [%{"type" => "text", "value" => extra}]}
            }
          ]
        })

        assert block_text(slug, "b-body") == body
        assert block_text(slug, "b-extra") == extra
        assert eventually_renders(reader, body) =~ extra
        assert reader.pid == reader_pid
        assert render(reader) =~ "Edit on the link probe"
      end
    end

    test "paper-ops invalid payloads reject a prior successful save without mutating", %{
      conn: conn,
      slug: slug
    } do
      {:ok, view, _html} = live(writer_conn(conn), "/papers/#{slug}")
      render_click(view, "paper-toggle-edit", %{})

      render_hook(view, "paper-ops", %{
        "request_id" => Ecto.UUID.generate(),
        "if_rev" => assigns_of(view).paper_rev,
        "ops" => [
          %{
            "op" => "patch-block",
            "id" => "b-body",
            "patch" => %{"content" => [%{"type" => "text", "value" => "Saved first"}]}
          }
        ]
      })

      assert assigns_of(view).last_save_ok? == true
      assert block_text(slug, "b-body") == "Saved first"
      before = stored_blocks(slug)

      valid_ops = [
        %{
          "op" => "patch-block",
          "id" => "b-body",
          "patch" => %{"content" => [%{"type" => "text", "value" => "Must not land"}]}
        }
      ]

      invalid_payloads = [
        %{"request_id" => Ecto.UUID.generate(), "ops" => []},
        %{"request_id" => Ecto.UUID.generate(), "ops" => "not-a-list"},
        %{"ops" => valid_ops},
        %{"request_id" => "not-a-uuid", "ops" => valid_ops},
        %{}
      ]

      Enum.reduce(invalid_payloads, socket_of(view), fn params, socket ->
        assert {:reply, %{saved: false}, rejected_socket} =
                 BulldocsLive.handle_event("paper-ops", params, socket)

        assert rejected_socket.assigns.last_save_ok? == false
        assert rejected_socket.assigns.save_status == "Save failed"
        assert stored_blocks(slug) == before
        rejected_socket
      end)
    end

    test "single-op rejection cannot reuse an earlier successful acknowledgement", %{
      conn: conn,
      slug: slug
    } do
      {:ok, view, _html} = live(writer_conn(conn), "/papers/#{slug}")
      render_click(view, "paper-toggle-edit", %{})

      op = %{
        "op" => "patch-block",
        "id" => "b-body",
        "patch" => %{"text" => "Saved"},
        "if_rev" => assigns_of(view).paper_rev
      }

      assert {:reply, %{saved: true}, saved_socket} =
               BulldocsLive.handle_event("paper-op", op, socket_of(view))

      before = stored_blocks(slug)

      for {params, socket} <- [
            {%{}, saved_socket},
            {op, Phoenix.Component.assign(saved_socket, :can_edit?, false)},
            {op, Phoenix.Component.assign(saved_socket, :slug, nil)}
          ] do
        assert {:reply, %{saved: false}, rejected_socket} =
                 BulldocsLive.handle_event("paper-op", params, socket)

        assert rejected_socket.assigns.last_save_ok? == false
        assert rejected_socket.assigns.save_status == "Save failed"
        assert stored_blocks(slug) == before
      end
    end

    test "fallback autosave acknowledges only the current successful write", %{
      conn: conn,
      slug: slug
    } do
      {:ok, view, _html} = live(writer_conn(conn), "/papers/#{slug}")
      render_click(view, "paper-toggle-edit", %{})

      assert {:reply, %{saved: true}, saved_socket} =
               BulldocsLive.handle_event(
                 "paper-block-autosave",
                 %{
                   "block_id" => "b-body",
                   "text" => "Fallback saved",
                   "if_rev" => assigns_of(view).paper_rev
                 },
                 socket_of(view)
               )

      assert block_text(slug, "b-body") == "Fallback saved"
      before = stored_blocks(slug)

      for params <- [%{}, %{"block_id" => nil}] do
        assert {:reply, %{saved: false}, rejected_socket} =
                 BulldocsLive.handle_event("paper-block-autosave", params, saved_socket)

        assert rejected_socket.assigns.last_save_ok? == false
        assert rejected_socket.assigns.save_status == "Save failed"
        assert stored_blocks(slug) == before
      end

      denied_socket = Phoenix.Component.assign(saved_socket, :can_edit?, false)

      assert {:reply, %{saved: false}, rejected_socket} =
               BulldocsLive.handle_event(
                 "paper-block-autosave",
                 %{
                   "block_id" => "b-body",
                   "text" => "Must not land",
                   "if_rev" => saved_socket.assigns.paper_rev
                 },
                 denied_socket
               )

      assert rejected_socket.assigns.last_save_ok? == false
      assert stored_blocks(slug) == before
    end

    test "paper-ops replays one committed request and reauthorizes before replay", %{
      conn: conn,
      slug: slug
    } do
      raw = "eol-replay-writer-#{System.unique_integer([:positive])}"

      {:ok, token} =
        Auth.create_token(
          raw,
          "eol replay writer",
          @dataset,
          ["read", "write", "publish"],
          Barkpark.TenancyFixtures.default_workspace_id!()
        )

      {:ok, view, _html} = live(as_token(conn, raw), "/papers/#{slug}")
      render_click(view, "paper-toggle-edit", %{})

      request_id = Ecto.UUID.generate()

      params = %{
        "request_id" => request_id,
        "if_rev" => assigns_of(view).paper_rev,
        "ops" => [
          %{
            "op" => "append-block",
            "block" => %{
              "id" => "replay-once",
              "type" => "paragraph",
              "content" => [%{"type" => "text", "value" => "Only once"}]
            }
          }
        ]
      }

      assert {:reply,
              %{
                saved: true,
                request_id: ^request_id,
                replayed: false,
                rev: committed_rev
              }, committed_socket} =
               BulldocsLive.handle_event("paper-ops", params, socket_of(view))

      committed_blocks = stored_blocks(slug)
      assert Enum.count(committed_blocks, &(&1["id"] == "replay-once")) == 1

      assert {:reply,
              %{
                saved: true,
                request_id: ^request_id,
                replayed: true,
                rev: ^committed_rev
              }, replayed_socket} =
               BulldocsLive.handle_event("paper-ops", params, committed_socket)

      assert stored_blocks(slug) == committed_blocks

      {:ok, _revoked} = Auth.revoke_token(token)

      assert {:reply, %{saved: false, request_id: ^request_id}, denied_socket} =
               BulldocsLive.handle_event("paper-ops", params, replayed_socket)

      assert denied_socket.assigns.last_save_ok? == false
      assert stored_blocks(slug) == committed_blocks

      assert {:reply, %{saved: false, request_id: ^request_id}, denied_again_socket} =
               BulldocsLive.handle_event("paper-ops", params, denied_socket)

      assert denied_again_socket.assigns.last_save_ok? == false
      assert stored_blocks(slug) == committed_blocks
    end

    test "a lost structural acknowledgement replays once and revoked retries stay denied", %{
      conn: conn,
      slug: slug
    } do
      raw = "eol-structural-replay-#{System.unique_integer([:positive])}"

      {:ok, token} =
        Auth.create_token(
          raw,
          "eol structural replay",
          @dataset,
          ["read", "write", "publish"],
          Barkpark.TenancyFixtures.default_workspace_id!()
        )

      {:ok, view, _html} = live(as_token(conn, raw), "/papers/#{slug}")
      render_click(view, "paper-toggle-edit", %{})

      request_id = Ecto.UUID.generate()

      params = %{
        "block-type" => "paragraph",
        "request_id" => request_id,
        "if_rev" => assigns_of(view).paper_rev
      }

      before = stored_blocks(slug)

      assert {:reply,
              %{saved: true, request_id: ^request_id, replayed: false, rev: committed_rev},
              committed_socket} =
               BulldocsLive.handle_event("paper-add-block", params, socket_of(view))

      committed_blocks = stored_blocks(slug)
      assert length(committed_blocks) == length(before) + 1

      assert {:reply,
              %{saved: true, request_id: ^request_id, replayed: true, rev: ^committed_rev},
              replayed_socket} =
               BulldocsLive.handle_event("paper-add-block", params, committed_socket)

      assert stored_blocks(slug) == committed_blocks

      {:ok, _revoked} = Auth.revoke_token(token)

      assert {:reply, %{saved: false, request_id: ^request_id}, denied_socket} =
               BulldocsLive.handle_event("paper-add-block", params, replayed_socket)

      assert {:reply, %{saved: false, request_id: ^request_id}, _denied_again_socket} =
               BulldocsLive.handle_event("paper-add-block", params, denied_socket)

      assert stored_blocks(slug) == committed_blocks
    end

    test "a client-authored single insert keeps its wire block id for following ops", %{
      conn: conn,
      slug: slug
    } do
      {:ok, view, _html} = live(writer_conn(conn), "/papers/#{slug}")
      render_click(view, "paper-toggle-edit", %{})

      insert = %{
        "op" => "append-block",
        "block" => %{
          "id" => "client-authored-id",
          "type" => "paragraph",
          "content" => [%{"type" => "text", "value" => "Inserted"}]
        },
        "request_id" => Ecto.UUID.generate(),
        "if_rev" => assigns_of(view).paper_rev
      }

      assert {:reply, %{saved: true}, inserted_socket} =
               BulldocsLive.handle_event("paper-op", insert, socket_of(view))

      assert block_text(slug, "client-authored-id") == "Inserted"

      patch = %{
        "op" => "patch-block",
        "id" => "client-authored-id",
        "patch" => %{"content" => [%{"type" => "text", "value" => "Patched"}]},
        "request_id" => Ecto.UUID.generate(),
        "if_rev" => inserted_socket.assigns.paper_rev
      }

      assert {:reply, %{saved: true}, _patched_socket} =
               BulldocsLive.handle_event("paper-op", patch, inserted_socket)

      assert block_text(slug, "client-authored-id") == "Patched"
    end

    test "a revoked edit link cannot retrieve a structural receipt on repeated retry", %{
      conn: conn,
      slug: slug,
      default_ws: ws,
      default_proj: proj
    } do
      {:ok, {raw, link}} =
        Links.create(%{
          workspace_id: ws.id,
          project_id: proj.id,
          dataset: @dataset,
          kind: "doc",
          ref_type: "paper",
          ref_id: slug,
          access: "edit"
        })

      path = "/w/#{ws.slug}/p/#{proj.slug}/papers/#{slug}?share=#{raw}"
      {:ok, view, _html} = live(conn, path)
      render_click(view, "paper-toggle-edit", %{})
      request_id = Ecto.UUID.generate()

      params = %{
        "block-type" => "paragraph",
        "request_id" => request_id,
        "if_rev" => assigns_of(view).paper_rev
      }

      assert {:reply, %{saved: true}, committed_socket} =
               BulldocsLive.handle_event("paper-add-block", params, socket_of(view))

      committed_blocks = stored_blocks(slug)
      {:ok, _revoked} = Links.revoke(link.id)

      assert {:reply, %{saved: false, request_id: ^request_id}, denied_socket} =
               BulldocsLive.handle_event("paper-add-block", params, committed_socket)

      assert {:reply, %{saved: false, request_id: ^request_id}, _denied_again_socket} =
               BulldocsLive.handle_event("paper-add-block", params, denied_socket)

      assert stored_blocks(slug) == committed_blocks
    end

    # Revocation closes the view. The write handlers must also reject
    # request-less events on a socket captured before that disconnect.
    test "a revoked token cannot keep writing through the request-less op path", %{
      conn: conn,
      slug: slug
    } do
      raw = "eol-requestless-#{System.unique_integer([:positive])}"

      {:ok, token} =
        Auth.create_token(
          raw,
          "eol requestless",
          @dataset,
          ["read", "write", "publish"],
          Barkpark.TenancyFixtures.default_workspace_id!()
        )

      {:ok, view, _html} = live(as_token(conn, raw), "/papers/#{slug}")
      render_click(view, "paper-toggle-edit", %{})

      render_hook(view, "paper-op", %{
        "op" => "patch-block",
        "id" => "b-body",
        "if_rev" => assigns_of(view).paper_rev,
        "patch" => %{"content" => [%{"type" => "text", "value" => "Before revoke"}]}
      })

      assert assigns_of(view).last_save_ok? == true
      before = stored_blocks(slug)
      socket = socket_of(view)

      {:ok, _revoked} = Auth.revoke_token(token)
      assert_redirect(view, "/login", 2_000)

      patch = %{
        "op" => "patch-block",
        "id" => "b-body",
        "if_rev" => socket.assigns.paper_rev,
        "patch" => %{"content" => [%{"type" => "text", "value" => "After revoke"}]}
      }

      assert {:reply, %{saved: false}, _socket} =
               BulldocsLive.handle_event("paper-op", patch, socket)

      assert stored_blocks(slug) == before

      add_block = %{
        "block-type" => "paragraph",
        "if_rev" => socket.assigns.paper_rev
      }

      assert {:reply, %{saved: false}, _socket} =
               BulldocsLive.handle_event("paper-add-block", add_block, socket)

      assert stored_blocks(slug) == before
    end

    test "canvas readiness refresh pushes the shared display channels", %{conn: conn, slug: slug} do
      {:ok, view, _html} = live(writer_conn(conn), "/papers/#{slug}")
      render_click(view, "paper-toggle-edit", %{})

      assert_push_event(view, "bp:task-preview", %{previews: []})
      assert_push_event(view, "bp:block-html", %{renders: []})

      render_hook(view, "task-preview-refresh", %{})
      assert_push_event(view, "bp:task-preview", %{previews: []})
      assert_push_event(view, "bp:block-html", %{renders: []})
    end

    test "slash insertion and ghost materialization persist through reader canvas events", %{
      conn: conn,
      slug: slug
    } do
      {:ok, view, _html} = live(writer_conn(conn), "/papers/#{slug}")
      render_click(view, "paper-toggle-edit", %{})

      render_hook(view, "paper-slash-insert", %{
        "type" => "heading",
        "afterId" => "b-body",
        "if_rev" => assigns_of(view).paper_rev
      })

      blocks = stored_blocks(slug)
      body_index = Enum.find_index(blocks, &(&1["id"] == "b-body"))
      inserted = Enum.at(blocks, body_index + 1)
      assert inserted["type"] == "heading"
      assert String.starts_with?(inserted["id"], "b-")

      render_hook(view, "paper-materialize-slot", %{
        "kind" => "ingress",
        "after" => "b-head",
        "if_rev" => assigns_of(view).paper_rev
      })

      materialized =
        slug
        |> stored_blocks()
        |> Enum.find(&(&1["role"] == "ingress"))

      assert materialized["type"] == "paragraph"
      assert materialized["content"] == []
      assert assigns_of(view).save_status == "Auto-saved"
    end

    test "paper-add-block then paper-delete-block round-trips", %{conn: conn, slug: slug} do
      {:ok, view, _html} = live(writer_conn(conn), "/papers/#{slug}")
      render_click(view, "paper-toggle-edit", %{})

      before_ids = Enum.map(stored_blocks(slug), & &1["id"])

      render_hook(view, "paper-add-block", %{
        "block-type" => "paragraph",
        "if_rev" => assigns_of(view).paper_rev
      })

      after_ids = Enum.map(stored_blocks(slug), & &1["id"])
      assert length(after_ids) == length(before_ids) + 1

      [new_id] = after_ids -- before_ids
      assert Enum.map(assigns_of(view).edit_blocks, & &1["id"]) == after_ids

      render_hook(view, "paper-delete-block", %{
        "id" => new_id,
        "if_rev" => assigns_of(view).paper_rev
      })

      assert Enum.map(stored_blocks(slug), & &1["id"]) == before_ids
      assert Enum.map(assigns_of(view).edit_blocks, & &1["id"]) == before_ids
      refute flash_of(view)["error"]
    end

    test "paper-move-block reorders through the same move-block op", %{conn: conn, slug: slug} do
      {:ok, view, _html} = live(writer_conn(conn), "/papers/#{slug}")
      render_click(view, "paper-toggle-edit", %{})

      render_hook(view, "paper-move-block", %{
        "id" => "b-extra",
        "dir" => "up",
        "if_rev" => assigns_of(view).paper_rev
      })

      assert Enum.map(stored_blocks(slug), & &1["id"]) == ["b-head", "b-extra", "b-body"]
      assert Enum.map(assigns_of(view).edit_blocks, & &1["id"]) == ["b-head", "b-extra", "b-body"]
    end

    test "a rejected canvas save reports failure and the server keeps edit mode open", %{
      conn: conn,
      slug: slug
    } do
      {:ok, view, _html} = live(writer_conn(conn), "/papers/#{slug}")
      render_click(view, "paper-toggle-edit", %{})

      render_hook(view, "paper-op", %{
        "op" => "patch-block",
        "id" => "missing-block",
        "if_rev" => assigns_of(view).paper_rev,
        "patch" => %{"text" => "must not land"}
      })

      assert assigns_of(view).last_save_ok? == false
      assert assigns_of(view).save_status == "Save failed"

      still_editing = render_click(view, "paper-toggle-edit", %{})
      assert assigns_of(view).editing? == true
      assert still_editing =~ ~s(data-test-id="studio-paper-block-editor")

      render_hook(view, "paper-op", %{
        "op" => "patch-block",
        "id" => "b-body",
        "if_rev" => assigns_of(view).paper_rev,
        "patch" => %{"content" => [%{"type" => "text", "value" => "Recovered"}]}
      })

      assert assigns_of(view).last_save_ok? == true
      assert assigns_of(view).save_status == "Auto-saved"

      viewing = render_click(view, "paper-toggle-edit", %{})
      assert assigns_of(view).editing? == false
      assert viewing =~ "Recovered"
    end

    test "nested PaperFieldBlock messages persist through the reader parent", %{
      conn: conn,
      slug: slug
    } do
      {:ok, view, _html} = live(writer_conn(conn), "/papers/#{slug}")
      render_click(view, "paper-toggle-edit", %{})

      send(view.pid, {
        :paper_op,
        %{
          "op" => "patch-block",
          "id" => "b-body",
          "if_rev" => assigns_of(view).paper_rev,
          "patch" => %{"content" => [%{"type" => "text", "value" => "Nested saved"}]}
        }
      })

      render(view)
      assert block_text(slug, "b-body") == "Nested saved"
      assert assigns_of(view).last_save_ok? == true
      assert assigns_of(view).save_status == "Auto-saved"
    end
  end

  describe "criterion 3 — the View HTML is untouched when not editing" do
    test "a writer who never toggles renders the same article an anonymous reader does", %{
      conn: conn,
      slug: slug
    } do
      {:ok, _anon, anon_html} = live(scoped_conn(), "/papers/#{slug}")
      {:ok, _writer, writer_html} = live(writer_conn(conn), "/papers/#{slug}")

      # The ONLY difference is the edit bar; the article body is byte-identical.
      assert anon_article(anon_html) == anon_article(writer_html)

      assert anon_html
             |> LazyHTML.from_document()
             |> LazyHTML.query("#paper-edit-bar")
             |> Enum.count() == 0

      assert writer_html
             |> LazyHTML.from_document()
             |> LazyHTML.query("#paper-edit-bar")
             |> Enum.count() == 1
    end
  end

  # Run-4 Lane B (task-d0918477b5a4fa4c): a canvas batch the hollow ratchet
  # refuses answers with its reason and the STORED runs, so the host can put the
  # author's view back on storage. The ratchet itself is unchanged.
  test "a hollowing canvas batch is refused with its reason and the stored runs",
       %{conn: conn, slug: slug} do
    {:ok, view, _html} = live(writer_conn(conn), "/papers/#{slug}")
    render_click(view, "paper-toggle-edit", %{})
    request_id = Ecto.UUID.generate()

    empty = fn id -> %{"op" => "patch-block", "id" => id, "patch" => %{"content" => []}} end

    render_hook(view, "paper-ops", %{
      "request_id" => request_id,
      "if_rev" => assigns_of(view).paper_rev,
      "container_kind" => "document",
      "container_run_ids" => ["b-head", "b-body", "b-extra"],
      "ops" => [empty.("b-body"), empty.("b-extra")]
    })

    assert_reply(view, %{saved: false, request_id: ^request_id} = reply)
    assert reply[:rejected] == "halted"
    assert reply[:reason] == Barkpark.Content.Papers.Hollow.ratchet_message()
    assert Jason.encode!(reply[:runs]) =~ "Original body text"

    {:ok, stored} = Content.get_document(slug, "paper", @dataset)
    assert Jason.encode!(stored.content["blocks"]) =~ "Original body text"
  end

  test "a canvas batch whose operations are refused names the rule", %{conn: conn, slug: slug} do
    {:ok, view, _html} = live(writer_conn(conn), "/papers/#{slug}")
    render_click(view, "paper-toggle-edit", %{})
    request_id = Ecto.UUID.generate()

    render_hook(view, "paper-ops", %{
      "request_id" => request_id,
      "if_rev" => assigns_of(view).paper_rev,
      "container_kind" => "document",
      "container_run_ids" => ["b-head", "b-body", "b-extra"],
      "ops" => [%{"op" => "patch-block", "id" => "missing", "patch" => %{"content" => []}}]
    })

    assert_reply(view, %{saved: false, request_id: ^request_id} = reply)
    assert reply[:rejected] == "block_not_found"
    assert reply[:reason] == "This edit was not saved. Your text is still here."
  end

  # The Edit/View toggle's visible label.
  defp toggle_label(html) do
    case Regex.run(~r/id="paper-edit-toggle"[^>]*>(.*?)<\/button>/s, html) do
      [_, label] -> String.trim(label)
      _ -> flunk("no #paper-edit-toggle in the render")
    end
  end

  # The <article id="paper-body" …> subtree — the View surface the parity
  # workflow audits. Compared verbatim across viewers.
  defp anon_article(html) do
    case Regex.run(~r/<article id="paper-body".*?<\/article>/s, html) do
      [article] -> article
      _ -> flunk("no #paper-body article in:\n#{html}")
    end
  end
end
