defmodule BarkparkWeb.Studio.DeskVisionListenTest do
  @moduledoc """
  Vision's Listen on the desk (J37, TanStack's `vision-listen.ts`), over the
  desk's own LiveView socket (`Desk.VisionListen`, `VisionListenStream`): no
  token in the page, and the server holds each Listen to the socket's
  workspace, project and dataset. The browser half is `__desk_vision.test.mjs` §9.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content.Broadcast
  alias Barkpark.Repo
  alias Barkpark.Tenancy
  alias Barkpark.TenancyFixtures
  alias BarkparkWeb.Studio.Desk.VisionListen
  alias BarkparkWeb.Studio.Desk.VisionListenStream

  @dataset "production"
  @event "desk-vision-listen"

  setup do
    {ws, proj} = TenancyFixtures.ensure_default_scope!()
    tag = System.unique_integer([:positive])
    staging = "dvl-staging-#{tag}"
    {:ok, _} = Tenancy.create_dataset(proj.id, %{slug: staging, name: "Staging #{tag}"})

    ws_b = TenancyFixtures.create_workspace!()
    proj_b = TenancyFixtures.create_project!(ws_b)

    {:ok,
     ws: ws,
     proj: proj,
     ws_b: ws_b,
     proj_b: proj_b,
     staging: staging,
     tag: tag,
     vision: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk/_tools/vision"}
  end

  defp signed_in(c, opts \\ []) do
    raw = "dvl-token-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "dvl", @dataset, ["read", "write", "admin"], c.ws.id, opts)
    Plug.Test.init_test_session(scoped_conn(), %{"api_token" => raw})
  end

  defp listen(view, payload),
    do:
      render_hook(
        view,
        "vision-listen-start",
        Map.merge(%{"id" => 7, "dataset" => @dataset}, payload)
      )

  defp probe(c), do: "dvl-#{c.tag}-#{System.unique_integer([:positive])}"

  defp stream_pid(view) do
    case :sys.get_state(view.pid).socket.assigns[:vision_listen] do
      %{pid: pid} -> pid
      _ -> nil
    end
  end

  defp subscribers(topic), do: Registry.lookup(Barkpark.PubSub, topic)

  test "the page names no token, and Listen sits beside Fetch, as TanStack's", c do
    {:ok, _view, html} = live(signed_in(c), c.vision)

    button =
      html |> LazyHTML.from_document() |> LazyHTML.query("#dk-vision button[data-vision-listen]")

    assert Enum.count(button) == 1
    assert LazyHTML.attribute(button, "aria-pressed") == ["false"]
    assert LazyHTML.text(button) =~ "Listen"
    root = html |> LazyHTML.from_document() |> LazyHTML.query("#dk-vision") |> LazyHTML.to_html()
    refute root =~ ~r/data-token|bearer|dvl-token-/i
  end

  test "Listen uses a BarkUI secondary surface and a 1 px boundary",
       c do
    {:ok, _view, html} = live(signed_in(c), c.vision)

    assert html =~
             ".dk .dk-vision-listen { background: var(--bark-base-muted); box-shadow: inset 0 0 0 1px var(--bark-base-input); color: var(--bark-base-foreground); }"

    assert html =~
             ~S|.dk .dk-vision-listen:hover:not([aria-disabled="true"]) { background: var(--bark-base-muted-hover); box-shadow: inset 0 0 0 1px var(--bark-base-input); color: var(--bark-base-foreground); }|

    # Fetch's blue under the pointer is Fetch's alone: a Listen waiting on bad
    # Params (aria-disabled) keeps its soft fill, as TanStack's.
    assert html =~ ".dk .dk-vision-fetch:not(.dk-vision-listen):hover { background: color-mix("
    refute html =~ ".dk .dk-vision-fetch:hover {"
  end

  # task-114282a27782b443: TanStack's Listen waiting on bad Params keeps
  # full opacity and greys its word and icon to chip-off-fg (styles.css
  # .vision-actions .btn:not(.btn-primary):disabled).
  test "a disabled Listen uses muted ink at full opacity",
       c do
    {:ok, _view, html} = live(signed_in(c), c.vision)

    assert html =~
             ~S|.dk .dk-vision-listen[aria-disabled="true"], .dk .dk-vision-listen[aria-disabled="true"] svg { color: var(--bark-base-muted-foreground); }|

    # Neither is dimmed with opacity (task-c14b12cd6aa086ba).
    refute html =~ ~r/\.dk-vision-(fetch|listen)[^{]*\[aria-disabled="true"\][^{]*\{[^}]*opacity/
  end

  # task-c14b12cd6aa086ba: TanStack's Fetch waiting on bad Params greys as a
  # disabled Publish (styles.css `.vision-actions .btn-primary:disabled`:
  # --publish-disabled-bg/-fg), and its disabled Listen under the pointer
  # has no fill (`.btn:not(.danger):disabled:hover { background: none }`
  # outranks the secondary fill).
  test "a disabled Fetch uses a muted surface and a disabled Listen has no hover fill",
       c do
    {:ok, _view, html} = live(signed_in(c), c.vision)

    assert html =~
             ~S|.dk .dk-vision-fetch:not(.dk-vision-listen)[aria-disabled="true"] { background: var(--bark-base-muted); color: var(--bark-base-muted-foreground); }|

    assert html =~ ~S|.dk .dk-vision-listen[aria-disabled="true"]:hover { background: none; }|
  end

  # task-f6ffad61b1efc426: TanStack draws the enabled Fetch's icon in its
  # --primary-btn-icon (styles.css `.btn-primary.vision-fetch svg`), a tint of
  # the blue, light #bfcbfe and dark #303c7a; a disabled Fetch's icon takes its
  # words' grey (`.vision-actions .btn-primary:disabled svg { color: inherit }`).
  test "Fetch uses the primary foreground for its icon and inherits the label color when disabled",
       c do
    {:ok, _view, html} = live(signed_in(c), c.vision)

    assert html =~
             ".dk .dk-vision-fetch:not(.dk-vision-listen) svg { color: var(--bark-base-primary-foreground); }"

    assert html =~
             ~S|.dk .dk-vision-fetch:not(.dk-vision-listen)[aria-disabled="true"] svg { color: inherit; }|
  end

  test "a change in this workspace and project comes back as the listen stream's mutation", c do
    {:ok, view, _html} = live(signed_in(c), c.vision)
    listen(view, %{"type" => "post", "qs" => "filter%5Btitle%5D=Listen+probe&perspective=drafts"})
    assert_push_event(view, @event, %{id: 7, kind: "open"})

    id = probe(c)

    TenancyFixtures.create_document_in!(
      c.ws,
      c.proj,
      "post",
      %{"doc_id" => id, "title" => "Listen probe"},
      @dataset
    )

    assert_push_event(view, @event, %{id: 7, kind: "mutation", event: event}, 2_000)
    assert event.documentId == "drafts." <> id
    assert event.type == "post"
    assert event.result["title"] == "Listen probe"

    # The filter narrows: another title is not this query's.
    TenancyFixtures.create_document_in!(
      c.ws,
      c.proj,
      "post",
      %{"doc_id" => probe(c), "title" => "Other"},
      @dataset
    )

    refute_push_event(view, @event, %{kind: "mutation"}, 300)
  end

  test "a personal token on a member seat hears only readable rows and fields", c do
    scope = [workspace_id: c.ws.id, project_id: c.proj.id]
    type = "listen_owned"

    {:ok, _} =
      Barkpark.Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Listen owned",
          "owner_scoped" => true,
          "fields" => [%{"name" => "notes", "type" => "string", "private" => true}]
        },
        @dataset,
        scope
      )

    {:ok, holder} =
      Barkpark.Accounts.register_user(%{
        email: "listen-holder-#{c.tag}@example.com",
        password: "correct-horse-battery"
      })

    {:ok, _} = Tenancy.Auth.create_membership(c.ws.id, holder.id, "admin", "user")
    raw = "dvl-pat-" <> Ecto.UUID.generate()

    {:ok, token} =
      Auth.create_token(raw, "dvl", @dataset, ~w(read write admin), c.ws.id,
        owner_user_id: holder.id
      )

    {:ok, _} = Tenancy.Members.update_role(c.ws.id, %{type: :api_token, id: token.id}, "member")
    conn = Plug.Test.init_test_session(scoped_conn(), %{"api_token" => raw})
    {:ok, view, _} = live(conn, c.vision)
    assert :sys.get_state(view.pid).socket.assigns.caps.write
    listen(view, %{"type" => type, "qs" => "perspective=drafts"})
    assert_push_event(view, @event, %{kind: "open"})

    for {id, uid} <- [{"foreign", Ecto.UUID.generate()}, {"mine", holder.id}] do
      {:ok, _} =
        Barkpark.Content.create_document(
          type,
          %{"doc_id" => id, "title" => id, "content" => %{"notes" => "Private notes"}},
          @dataset,
          [caller_context: Barkpark.Content.CallerContext.from_user(uid, load_grants: false)] ++
            scope
        )
    end

    assert_push_event(
      view,
      @event,
      %{kind: "mutation", event: %{documentId: "drafts.mine", result: result}},
      2_000
    )

    assert result["title"] == "mine"
    refute Map.has_key?(result, "notes")

    refute_push_event(
      view,
      @event,
      %{kind: "mutation", event: %{documentId: "drafts.foreign"}},
      200
    )
  end

  test "a lost seat cannot start Listen or receive another mutation", c do
    {view, token} = token_view(c)
    listen(view, %{"type" => "post", "qs" => "perspective=drafts"})
    assert_push_event(view, @event, %{kind: "open"})

    pid = stream_pid(view)
    monitor = Process.monitor(pid)

    # A lost seat notification must not be required for the stream to stop.
    c.ws.id |> then(&Tenancy.Auth.membership(token, &1)) |> Repo.delete!()

    TenancyFixtures.create_document_in!(
      c.ws,
      c.proj,
      "post",
      %{"doc_id" => probe(c), "title" => "Cut seat"},
      @dataset
    )

    assert_push_event(view, @event, %{kind: "stopped"}, 2_000)
    refute_push_event(view, @event, %{kind: "mutation"}, 100)
    assert_receive {:DOWN, ^monitor, :process, ^pid, _}, 2_000

    listen(view, %{"type" => "post", "qs" => "perspective=drafts"})
    assert_push_event(view, @event, %{kind: "error"})
    assert stream_pid(view) == nil
  end

  test "an admin to owner role change stops Listen even with identical caps", c do
    {view, token} = token_view(c)
    listen(view, %{"type" => "post", "qs" => "perspective=drafts"})
    assert_push_event(view, @event, %{kind: "open"})

    pid = stream_pid(view)
    monitor = Process.monitor(pid)
    caps = :sys.get_state(view.pid).socket.assigns.caps

    {:ok, _} =
      Tenancy.Members.update_role(c.ws.id, %{type: :api_token, id: token.id}, "owner")

    assert_push_event(view, @event, %{kind: "stopped"}, 2_000)
    assert_receive {:DOWN, ^monitor, :process, ^pid, _}, 2_000
    assert :sys.get_state(view.pid).socket.assigns.caps == caps

    listen(view, %{"type" => "post", "qs" => "perspective=drafts"})
    assert_push_event(view, @event, %{kind: "open"})
    assert is_pid(stream_pid(view))
  end

  defp token_view(c) do
    raw = "dvl-seat-" <> Ecto.UUID.generate()
    {:ok, token} = Auth.create_token(raw, "dvl", @dataset, ~w(read write admin), c.ws.id)
    conn = Plug.Test.init_test_session(scoped_conn(), %{"api_token" => raw})
    {:ok, view, _html} = live(conn, c.vision)
    {view, token}
  end

  test "workspace B's changes never reach A, even on A's own topic", c do
    {:ok, view, _html} = live(signed_in(c), c.vision)
    listen(view, %{"type" => "post", "qs" => "perspective=drafts"})
    assert_push_event(view, @event, %{kind: "open"})

    # B's real write, in a dataset of the same name.
    TenancyFixtures.create_document_in!(
      c.ws_b,
      c.proj_b,
      "post",
      %{"doc_id" => probe(c), "title" => "B secret"},
      @dataset
    )

    # And B's change put on A's topic and on the shared one: dropped by the workspace check.
    msg = %{
      event_id: 1,
      type: "post",
      mutation: "update",
      doc_id: "drafts.b-only",
      rev: "r1",
      previous_rev: nil,
      workspace_id: c.ws_b.id,
      project_id: c.proj_b.id,
      document: %{"_id" => "drafts.b-only", "title" => "B secret"}
    }

    Phoenix.PubSub.broadcast(
      Barkpark.PubSub,
      Broadcast.workspace_list_topic(@dataset, c.ws.id),
      {:document_changed, msg}
    )

    Phoenix.PubSub.broadcast(
      Barkpark.PubSub,
      Broadcast.global_list_topic(@dataset),
      {:document_changed, msg}
    )

    # Even one that names A's project: only the workspace check stops it.
    forged = %{msg | doc_id: "drafts.b-forged", project_id: c.proj.id}

    Phoenix.PubSub.broadcast(
      Barkpark.PubSub,
      Broadcast.workspace_list_topic(@dataset, c.ws.id),
      {:document_changed, forged}
    )

    # Another project of A is not this page's either.
    proj_a2 = TenancyFixtures.create_project!(c.ws)

    TenancyFixtures.create_document_in!(
      c.ws,
      proj_a2,
      "post",
      %{"doc_id" => probe(c), "title" => "A2"},
      @dataset
    )

    refute_push_event(view, @event, %{kind: "mutation"}, 500)

    # A's own change still comes, so the silence above is the fence, not a dead stream.
    TenancyFixtures.create_document_in!(
      c.ws,
      c.proj,
      "post",
      %{"doc_id" => probe(c), "title" => "A"},
      @dataset
    )

    assert_push_event(
      view,
      @event,
      %{kind: "mutation", event: %{result: %{"title" => "A"}}},
      2_000
    )
  end

  test "a dataset-bound token's session gets no other dataset", c do
    {:ok, view, _html} = live(signed_in(c, dataset_bound: true), c.vision)
    listen(view, %{"dataset" => c.staging, "type" => "post", "qs" => "perspective=drafts"})
    assert_push_event(view, @event, %{id: 7, kind: "error", message: message})
    assert message =~ "dataset"
    assert stream_pid(view) == nil
    assert subscribers(Broadcast.workspace_list_topic(c.staging, c.ws.id)) == []

    TenancyFixtures.create_document_in!(
      c.ws,
      c.proj,
      "post",
      %{"doc_id" => probe(c), "title" => "Staging"},
      c.staging
    )

    refute_push_event(view, @event, %{kind: "mutation"}, 300)

    # A dataset of another workspace, or one no page lists, is refused for any token.
    {:ok, view, _html} = live(signed_in(c), c.vision)
    listen(view, %{"dataset" => "dvl-nowhere-#{c.tag}", "type" => "post", "qs" => ""})
    assert_push_event(view, @event, %{kind: "error"})

    # Nor is a page of another dataset open to it: the desk refuses it before any
    # socket (VisionListen refuses such a dataset too, as a second fence).
    staging_page = "/w/#{c.ws.slug}/p/#{c.proj.slug}/d/#{c.staging}/studio/_desk/_tools/vision"
    refused = get(signed_in(c, dataset_bound: true), staging_page)
    assert refused.halted and refused.status not in [200, 301, 302, 303]

    # Its own dataset it may follow.
    {:ok, view, _html} = live(signed_in(c, dataset_bound: true), c.vision)
    listen(view, %{"type" => "post", "qs" => ""})
    assert_push_event(view, @event, %{kind: "open"})
  end

  test "an unbound admin may follow another dataset the page lists", c do
    {:ok, view, _html} = live(signed_in(c), c.vision)
    listen(view, %{"dataset" => c.staging, "type" => "post", "qs" => ""})
    assert_push_event(view, @event, %{kind: "open"})
    id = probe(c)

    TenancyFixtures.create_document_in!(
      c.ws,
      c.proj,
      "post",
      %{"doc_id" => id, "title" => "S"},
      c.staging
    )

    assert_push_event(view, @event, %{kind: "mutation", event: %{documentId: documentId}}, 2_000)
    assert documentId == "drafts." <> id
  end

  test "unmount stops the subscription", c do
    {:ok, view, _html} = live(signed_in(c), c.vision)
    listen(view, %{"type" => "post", "qs" => ""})
    assert_push_event(view, @event, %{kind: "open"})
    pid = stream_pid(view)
    topic = Broadcast.workspace_list_topic(@dataset, c.ws.id)

    assert Enum.any?(subscribers(topic), &(elem(&1, 0) == pid)), "the stream is subscribed"

    ref = Process.monitor(pid)

    # A normal exit, which a link would not carry: the stream watches the LiveView instead.
    GenServer.stop(view.pid, :normal)
    assert_receive {:DOWN, ^ref, :process, ^pid, _}, 2_000
    # The registry forgets a dead subscriber a moment after it dies.
    assert gone?(topic, pid)
  end

  defp gone?(topic, pid, tries \\ 50) do
    cond do
      not Enum.any?(subscribers(topic), &(elem(&1, 0) == pid)) -> true
      tries == 0 -> false
      true -> Process.sleep(20) && gone?(topic, pid, tries - 1)
    end
  end

  test "Stop, a new Listen, a dataset change and leaving Vision each end the stream", c do
    {:ok, view, _html} = live(signed_in(c), c.vision)

    listen(view, %{"type" => "post", "qs" => ""})
    first = stream_pid(view)
    ref = Process.monitor(first)
    render_hook(view, "vision-listen-stop", %{})
    assert_receive {:DOWN, ^ref, :process, ^first, _}, 1_000
    assert stream_pid(view) == nil

    listen(view, %{"type" => "post", "qs" => ""})
    first = stream_pid(view)
    ref = Process.monitor(first)
    listen(view, %{"id" => 8, "type" => "post", "qs" => ""})
    assert_receive {:DOWN, ^ref, :process, ^first, _}, 1_000
    assert is_pid(stream_pid(view))

    # The page's dataset changes: the stream ends and the page is told.
    second = stream_pid(view)
    ref = Process.monitor(second)

    render_patch(
      view,
      "/w/#{c.ws.slug}/p/#{c.proj.slug}/d/#{c.staging}/studio/_desk/_tools/vision"
    )

    assert_receive {:DOWN, ^ref, :process, ^second, _}, 1_000
    assert_push_event(view, @event, %{id: 8, kind: "stopped"})

    # Leaving Vision for the desk's panes.
    listen(view, %{"dataset" => c.staging, "type" => "post", "qs" => ""})
    third = stream_pid(view)
    ref = Process.monitor(third)
    render_patch(view, "/w/#{c.ws.slug}/p/#{c.proj.slug}/d/#{c.staging}/studio/_desk")
    assert_receive {:DOWN, ^ref, :process, ^third, _}, 1_000
  end

  test "a killed stream process shows the listener closed", c do
    {:ok, view, _html} = live(signed_in(c), c.vision)
    listen(view, %{"type" => "post", "qs" => ""})
    assert_push_event(view, @event, %{id: 7, kind: "open"})
    pid = stream_pid(view)

    # Killed, it says nothing first: the LiveView's monitor is all the page hears.
    Process.exit(pid, :kill)
    assert_push_event(view, @event, %{id: 7, kind: "closed"}, 1_000)
    assert stream_pid(view) == nil
  end

  test "GROQ follows the types it names, with its filter and Params; a query naming none is refused",
       c do
    {:ok, view, _html} = live(signed_in(c), c.vision)

    listen(view, %{
      "query" => "*[title == $t]",
      "params" => %{"t" => "x"},
      "perspective" => "drafts"
    })

    assert_push_event(view, @event, %{kind: "error", message: message})
    assert message =~ "add a _type filter"
    assert stream_pid(view) == nil

    listen(view, %{
      "query" => ~s(*[_type == "post" && title == $t]{title}),
      "params" => %{"t" => "Heard"},
      "perspective" => "drafts"
    })

    assert_push_event(view, @event, %{kind: "open"})

    TenancyFixtures.create_document_in!(
      c.ws,
      c.proj,
      "post",
      %{"doc_id" => probe(c), "title" => "Not heard"},
      @dataset
    )

    TenancyFixtures.create_document_in!(
      c.ws,
      c.proj,
      "page",
      %{"doc_id" => probe(c), "title" => "Heard"},
      @dataset
    )

    refute_push_event(view, @event, %{kind: "mutation"}, 300)

    TenancyFixtures.create_document_in!(
      c.ws,
      c.proj,
      "post",
      %{"doc_id" => probe(c), "title" => "Heard"},
      @dataset
    )

    assert_push_event(
      view,
      @event,
      %{kind: "mutation", event: %{result: %{"title" => "Heard"}}},
      2_000
    )
  end

  test "long param names count toward the size cap", c do
    {:ok, view, _html} = live(signed_in(c), c.vision)
    name = String.duplicate("n", 32_800)

    listen(view, %{"query" => ~s(*[_type == "post"]), "params" => %{name => "x"}})

    assert_push_event(view, @event, %{kind: "error", message: message})
    assert message =~ "too long to send"
    assert stream_pid(view) == nil
  end

  test "an operator filter is refused, as the listen stream refuses it", c do
    {:ok, view, _html} = live(signed_in(c), c.vision)
    listen(view, %{"type" => "post", "qs" => "filter%5Btitle%5D%5Bcontains%5D=x"})
    assert_push_event(view, @event, %{kind: "error", message: message})
    assert message =~ "equality filters only"
  end

  test "at most per_second changes a second are shown; the rest are counted", c do
    {:ok, view, _html} = live(signed_in(c), c.vision)
    listen(view, %{"type" => "post", "qs" => ""})
    assert_push_event(view, @event, %{kind: "open"})
    max = VisionListenStream.per_second()
    topic = Broadcast.workspace_list_topic(@dataset, c.ws.id)

    for n <- 1..(max + 5) do
      msg = %{
        event_id: n,
        type: "post",
        mutation: "update",
        doc_id: "drafts.burst-#{n}",
        rev: "r",
        previous_rev: "q",
        workspace_id: c.ws.id,
        project_id: c.proj.id,
        document: %{"_id" => "drafts.burst-#{n}"}
      }

      Phoenix.PubSub.broadcast(Barkpark.PubSub, topic, {:document_changed, msg})
    end

    for _ <- 1..max, do: assert_push_event(view, @event, %{kind: "mutation"}, 1_000)
    refute_push_event(view, @event, %{kind: "mutation"}, 200)
    assert_push_event(view, @event, %{kind: "skipped", count: 5}, 1_500)
  end

  test "groq_types reads the types a query names, as TanStack's groqTypes" do
    assert VisionListen.groq_types(~s(*[_type == "post" && x == 1])) == ["post"]

    assert VisionListen.groq_types(~s(*[_type in ["a", 'b'] || _type=='c'])) |> Enum.sort() == [
             "a",
             "b",
             "c"
           ]

    assert VisionListen.groq_types("*[title == $t]") == []
  end

  test "the Listen words are in nb_NO" do
    Gettext.with_locale(BarkparkWeb.Gettext, "nb_NO", fn ->
      assert Gettext.gettext(BarkparkWeb.Gettext, "Listen") == "Lytt"
      assert Gettext.gettext(BarkparkWeb.Gettext, "Stop") == "Stopp"

      assert Gettext.gettext(BarkparkWeb.Gettext, "Listening for changes…") ==
               "Lytter etter endringer …"

      assert Gettext.gettext(BarkparkWeb.Gettext, "The listener closed") == "Lytteren ble lukket"
    end)
  end
end
