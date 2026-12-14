defmodule BarkparkWeb.Studio.StudioLiveSheetPresenceTest do
  @moduledoc """
  Sheets M4 — grid collaborator presence.

  Two LiveViewTest mounts on the same sheet prove the full presence loop
  through the real spine: the hosting StudioLive tracks each editor on the
  per-sheet topic (`Barkpark.Plugins.Sheets.Session.presence_topic/3` via
  `BarkparkWeb.Presence`); the SheetGrid component renders collaborators'
  cursors (colored outline + name tag), selection overlays and the
  emphasized editing tag; meta updates ride the component's `presence-meta`
  event (the hook's client-throttled frame) and the edit-start/commit/cancel
  editing lifecycle; a process exit becomes a presence leave. Colors are
  deterministic per user_id (`PresenceState.pick_color/1` — the studio
  in-bar identity convention, reused).

  `async: false` — sheet sessions are globally registered processes and
  presence diffs fan out across test-spawned LiveViews, same as the M2
  grid suite.

  ## Two flake shapes this suite family is guarded against

  ### 1. Peer-NAME refutations are scoped, never whole-document

  Every `render/1` of a LiveView carries the mount's root id, and LiveView
  builds it as `"phx-" <> Base.url_encode64(<<nanosecond::64, phash2::16,
  unique_integer::16>>)` (`Phoenix.LiveView.Utils.random_encoded_bytes/0`) —
  16 characters drawn from a 64-symbol alphabet. Any three-letter peer name
  therefore lands inside that id with probability ~14/64³ ≈ 1/18_700 per
  mount, and the draw `phx-GMYBobnrrpWUuvZB` really happened: it red-flagged
  a PR that changed one shell script and zero Elixir. `refute html =~ "Bob"`
  is not a check, it is a coin flip with long odds.

  A peer's name renders in exactly ONE element — the `.sheet-peer-tag` span
  inside `[data-test-id="sheet-peer-layer"]` (sheet_grid.ex `peer_layer/1`),
  and the whole layer is `:if`-gated off once the last peer leaves. So the
  rule for this family is: **peer-name assertions go through `peer_layer/1`
  or `peer_cursor/2`; class-name assertions ("sheet-peer-tag",
  "sheet-peer-editing") stay whole-document**, which is both collision-proof
  and strictly stronger. The same fix is applied in
  `sheets_m4_adversarial_test.exs` and `sheets_m4_proof_test.exs`.

  ### 2. Wall-clock budget census — the whole Studio/Sheets family

  The MEASURE test below used to be the only budget in this family whose
  bound sat within an order of magnitude of the measured value, which is why
  it was the only one that ever flaked (`frame_ms < 10`, min-of-10 wall
  clock, 12.7ms on a shared runner, task-cbbc484510ada2bc). It now counts
  reductions. Enumerated so the CLASS is closed, not the instance
  (`grep -rn ':timer.tc\|System.monotonic_time' test/` reproduces the
  sweep):

    - `studio_live_sheet_presence_test.exs` — `assert ratio < 1.5`, below.
      Load-proof: BEAM **reductions** (median of 10) of a moving and a no-op
      presence frame on a 500-row sheet over a 50-row one. Flat today (1.0x);
      any per-row work in the frame scales it with the rows.
    - `sheets/engine_perf_test.exs` — `assert ratio < 8.0` plus a 10_000ms
      absolute bound. Wall-clock, ~8x headroom, widened with a recorded
      rationale at `0027ed383` after the identical false-RED-under-load mode.
    - `studio/chat_transcript_window_test.exs` — `assert ratio < 30`. IMMUNE
      by construction: it counts BEAM **reductions**, not time, so scheduler
      noise cannot move it. Prefer this shape for any new guard.
    - `sheets_m1_proof_test.exs` — `assert latency_ms < 500`. A single
      wall-clock sample, but ~100x headroom over the observed few-ms
      op->delta round trip.
    - `sheets/session_test.exs` and `sheets_m3_m5_proof_test.exs`
      (`assert micros < 5_000_000`), `sheets/engine_test.exs`
      (`assert micros < 1_000_000`) — single samples carrying two to three
      orders of magnitude of headroom. They guard against hangs, not against
      micro-benchmark drift, and cannot coin-flip.
    - `sheets_grid_proof_test.exs` uses `System.monotonic_time/1` only as a
      `wait_until` deadline. Not a budget assertion.

  No other budget in the family is a coin flip. A NEW timing guard here
  should count reductions like the two above or, if it must use the clock,
  carry two orders of magnitude of headroom — a min-of-N wall-clock bound
  within 3x of the true cost still flaked on shared runners.

  """
  use BarkparkWeb.ConnCase, async: false

  # Plugins-off: the Sheets session runtime (Sheets.register_late_workers/1).
  @moduletag :requires_plugins

  import Phoenix.LiveViewTest

  alias Barkpark.Content
  alias BarkparkWeb.Studio.PresenceState

  @dataset "production"

  setup do
    stop_all_sessions()

    on_exit(fn ->
      stop_all_sessions()
      Application.delete_env(:barkpark, Barkpark.Plugins.Sheets.Session)
    end)

    put_cfg(debounce_ms: 60_000, idle_stop_ms: 60_000)
    seed_sheet_schema!()
    :ok
  end

  defp put_cfg(overrides) do
    base = Application.get_env(:barkpark, Barkpark.Plugins.Sheets.Session, [])

    Application.put_env(
      :barkpark,
      Barkpark.Plugins.Sheets.Session,
      Keyword.merge(base, overrides)
    )
  end

  defp stop_all_sessions do
    for {_, pid, _, _} <-
          Barkpark.SheetsSessionTestHelpers.session_children(),
        is_pid(pid) do
      try do
        GenServer.stop(pid, :normal, 5_000)
      catch
        :exit, _ -> :ok
      end
    end

    :ok
  end

  defp seed_sheet_schema! do
    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "sheet",
          "title" => "Sheets",
          "icon" => "grid",
          "visibility" => "private",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )
  end

  defp create_sheet!(slug, cells) do
    {:ok, doc} =
      Content.create_document(
        "sheet",
        %{
          "doc_id" => slug,
          "content" => %{"locale" => "nb-NO", "tabs" => [%{"name" => "Data", "cells" => cells}]}
        },
        @dataset
      )

    doc
  end

  # Mount Studio on a sheet AS a specific identity — the same localStorage
  # connect params the studio in-bar presence reads (user_id + user_name;
  # no stored color, so the deterministic palette pick applies).
  defp open_as!(slug, user_id, user_name) do
    conn =
      Phoenix.ConnTest.build_conn()
      |> put_connect_params(%{"user_id" => user_id, "user_name" => user_name})

    {:ok, view, html} = live(conn, scoped_studio("/d/#{@dataset}/studio/sheet/#{slug}"))
    {view, with_target(view, "#sheet-grid-#{slug}"), html}
  end

  # Peer decoration lives on the overlay layer (one box per cursor, one rect
  # per selection), never on the tds — see the SheetGrid moduledoc. Missing
  # boxes render as "" so `eventually` retries instead of raising.
  defp peer_cursor(view, ref) do
    selector = ~s(.sheet-peer-cursor[data-peer-cell="#{ref}"])
    if has_element?(view, selector), do: view |> element(selector) |> render(), else: ""
  end

  # A peer's NAME is rendered in exactly one place: the `.sheet-peer-tag`
  # span inside the presence overlay ([data-test-id="sheet-peer-layer"],
  # sheet_grid.ex peer_layer/1), and the whole layer disappears once the
  # last peer leaves. Refuting a short name against the WHOLE rendered
  # document is therefore a coin flip, not a check: the document also
  # carries LiveView's random base64url root id, and `phx-GMYBobnrrpWUuvZB`
  # contains the literal substring "Bob" — one such draw red-flagged a PR
  # that never touched sheets. Scope every peer-NAME refutation to this
  # helper; class-name refutations ("sheet-peer-tag", "sheet-peer-editing")
  # carry no collision risk and stay whole-document, which is stronger.
  # Absent layer renders as "" so `eventually` retries instead of raising.
  defp peer_layer(view) do
    selector = ~s([data-test-id="sheet-peer-layer"])
    if has_element?(view, selector), do: view |> element(selector) |> render(), else: ""
  end

  defp peer_selection(view, range) do
    selector = ~s(.sheet-peer-sel[data-peer-range="#{range}"])
    if has_element?(view, selector), do: view |> element(selector) |> render(), else: ""
  end

  # Presence diffs (Phoenix.Tracker) and LV re-renders are asynchronous —
  # retry the assertion briefly instead of sleeping a fixed eternity.
  defp eventually(fun, tries \\ 100)
  defp eventually(fun, 0), do: fun.()

  defp eventually(fun, tries) do
    fun.()
  rescue
    ExUnit.AssertionError ->
      Process.sleep(20)
      eventually(fun, tries - 1)
  end

  # ── join + color determinism ───────────────────────────────────────────────

  test "two editors on the same sheet see each other's join at the seeded A1 cursor" do
    create_sheet!("sp-join", %{"A1" => %{"v" => "x"}})
    {view1, _t1, _} = open_as!("sp-join", "alice-id-001", "Alice")
    {view2, _t2, _} = open_as!("sp-join", "bob-id-002", "Bob")

    # Each sees the OTHER's name tag parked at A1 (the tracked seed meta)…
    eventually(fn ->
      assert peer_cursor(view1, "A1") =~ "sheet-peer-tag"
      assert peer_cursor(view1, "A1") =~ "Bob"
      assert peer_cursor(view2, "A1") =~ "Alice"
    end)

    # …never their own (self is excluded from the peer list), and the tag
    # carries the deterministic palette color for the peer's user_id.
    refute peer_cursor(view1, "A1") =~ "Alice"
    refute peer_cursor(view2, "A1") =~ "Bob"
    assert peer_cursor(view1, "A1") =~ "background: #{PresenceState.pick_color("bob-id-002")}"
    assert peer_cursor(view2, "A1") =~ "background: #{PresenceState.pick_color("alice-id-001")}"
  end

  test "colors are deterministic per user_id from the fixed palette" do
    # Same user = same color, every call, and always a palette member.
    color = PresenceState.pick_color("carol-id-003")
    assert color == PresenceState.pick_color("carol-id-003")
    assert color =~ ~r/^#[0-9a-f]{6}$/

    palette = for uid <- 1..100, do: PresenceState.pick_color("user-#{uid}")
    assert palette |> Enum.uniq() |> length() <= 8
  end

  # ── cursor + selection ─────────────────────────────────────────────────────

  test "a presence-meta frame moves the peer cursor; a range renders the overlay" do
    create_sheet!("sp-cursor", %{})
    {view1, _t1, _} = open_as!("sp-cursor", "alice-id-001", "Alice")
    {_view2, t2, _} = open_as!("sp-cursor", "bob-id-002", "Bob")

    # Cursor move — the box leaves A1 and lands on B4 with the name tag.
    render_hook(t2, "presence-meta", %{"active" => "B4", "selection" => nil})

    eventually(fn ->
      assert peer_cursor(view1, "B4") =~ "sheet-peer-cursor"
      assert peer_cursor(view1, "B4") =~ "Bob"
      refute peer_cursor(view1, "A1") =~ "Bob"
    end)

    # Selection — ONE translucent rect covering exactly B2:C3 (default
    # 88x24 cells: x 44+88, y 25+24, two columns by two rows); anything
    # outside the rect stays clean because the rect ends at C3's edges.
    render_hook(t2, "presence-meta", %{"active" => "B2", "selection" => "B2:C3"})

    eventually(fn ->
      sel = peer_selection(view1, "B2:C3")
      assert sel =~ "sheet-peer-sel"
      assert sel =~ "left: 132px; top: 49px; width: 176px; height: 48px"
    end)
  end

  test "a malformed presence frame degrades to no cursor instead of erroring" do
    create_sheet!("sp-junk", %{})
    {view1, _t1, _} = open_as!("sp-junk", "alice-id-001", "Alice")
    {_view2, t2, _} = open_as!("sp-junk", "bob-id-002", "Bob")

    eventually(fn -> assert peer_cursor(view1, "A1") =~ "Bob" end)

    render_hook(t2, "presence-meta", %{"active" => "not-a-ref", "selection" => "junk"})

    eventually(fn -> refute render(view1) =~ "sheet-peer-tag" end)
  end

  # ── editing flag lifecycle ─────────────────────────────────────────────────

  test "edit-start emphasizes the peer tag on the edited cell; commit clears it" do
    create_sheet!("sp-edit", %{})
    {view1, _t1, _} = open_as!("sp-edit", "alice-id-001", "Alice")
    {view2, t2, _} = open_as!("sp-edit", "bob-id-002", "Bob")

    render_hook(t2, "cell-click", %{"ref" => "B2", "shift" => false})
    render_hook(t2, "edit-start", %{})

    eventually(fn ->
      assert peer_cursor(view1, "B2") =~ "sheet-peer-editing"
      assert peer_cursor(view1, "B2") =~ "Bob"
    end)

    render_hook(t2, "edit-commit", %{"value" => "42", "move" => "none"})

    eventually(fn ->
      # The soft lock lifts (LWW stood all along); the committed value
      # reached the other editor through the session delta.
      refute render(view1) =~ "sheet-peer-editing"
      assert render(view1) =~ ~s(data-v="42")
    end)

    # Cancel clears it too.
    render_hook(t2, "edit-start", %{})
    eventually(fn -> assert peer_cursor(view1, "B2") =~ "sheet-peer-editing" end)
    render_hook(t2, "edit-cancel", %{})
    eventually(fn -> refute render(view1) =~ "sheet-peer-editing" end)

    # view2 never saw a tag of ITSELF on the cell it edited (Alice's tag
    # sits parked at A1 — that one is legitimate).
    refute peer_cursor(view2, "B2") =~ "sheet-peer-tag"
  end

  # ── departure ──────────────────────────────────────────────────────────────

  test "a departing editor's cursor leaves with their process" do
    create_sheet!("sp-leave", %{})
    {view1, _t1, _} = open_as!("sp-leave", "alice-id-001", "Alice")
    {view2, _t2, _} = open_as!("sp-leave", "bob-id-002", "Bob")

    eventually(fn -> assert peer_cursor(view1, "A1") =~ "Bob" end)

    # Process exit -> presence leave -> the tag disappears for the survivor.
    Process.flag(:trap_exit, true)
    GenServer.stop(view2.pid)

    eventually(fn ->
      refute render(view1) =~ "sheet-peer-tag"
      refute peer_layer(view1) =~ "Bob"
    end)
  end

  # ── render cost (review-phase measurement) ─────────────────────────────────

  @tag timeout: 180_000
  test "MEASURE: a presence frame costs the same on a 500-row sheet as on a 50-row one" do
    small = presence_frame_reductions("sp-bench-50", 50)
    big = presence_frame_reductions("sp-bench-500", 500)

    for kind <- [:moving, :noop] do
      ratio = big[kind] / max(small[kind], 1)

      IO.puts(
        "[sheets-presence-bench] #{kind} presence frame: 50 rows #{small[kind]} reductions, " <>
          "500 rows #{big[kind]} reductions (ratio #{Float.round(ratio, 2)}x, n=10 medians)"
      )

      assert ratio < 1.5,
             "a #{kind} presence frame does per-row work: 50 rows -> #{small[kind]} reductions, " <>
               "500 rows -> #{big[kind]} reductions (ratio #{Float.round(ratio, 2)}x, expected < 1.5x)"
    end
  end

  # Work, not wall time: the BEAM reductions the LiveView process spends on one
  # synthetic peer frame, pushed through the same send_update spine
  # StudioLive's presence_diff handler rides. The :sys.get_state barrier
  # returns only after the update + re-render + diff. Two frames, both
  # measured raw: a moving frame (update + overlay re-render) and a no-op
  # frame (identical presences: update/2 runs, the render is skipped). The
  # barrier itself is flat in row count, so nothing is subtracted; a
  # subtraction would cancel per-row work in update/2 out of the result.
  #
  # Reductions do not move with CPU load, so most samples land on the exact
  # cost. The rest are off in both directions: a message or a GC inside the
  # window adds, and a reading taken while the process is still finishing
  # moves work into the next window. The median of 10 is the exact cost; the
  # minimum read 0.86x and 1.27x on loaded runs.
  #
  # Only the overlay layer may re-render on a presence frame, so both costs
  # are flat in row count (1.0x today). Any per-row work grows them with the
  # rows: a `@presences` read inside the row comprehension, re-deriving the
  # grid on every frame, or an O(cells) scan in update/2 each measure ~4-9x.
  #
  # This checks SCALING only. A constant extra cost per frame passes, and so
  # does a bigger payload: reductions do not charge message copying, so a
  # frame that pushes the whole cells map still reads 1.0x.
  defp presence_frame_reductions(slug, rows) do
    cells =
      for r <- 1..rows, c <- 1..8, into: %{} do
        {"#{<<?A + c - 1>>}#{r}", %{"v" => "r#{r}c#{c}"}}
      end

    create_sheet!(slug, cells)
    {view, _t, _} = open_as!(slug, "alice-id-001", "Alice")
    assert render(view) =~ ~s(data-ref="H#{rows}")

    frame = fn ref ->
      peer = %{
        user_id: "bench-bob",
        name: "Bob",
        color: nil,
        tab: 0,
        active: ref,
        selection: "C2:D5",
        editing: nil
      }

      {:reductions, before} = Process.info(view.pid, :reductions)

      Phoenix.LiveView.send_update(view.pid, BarkparkWeb.Studio.SheetGrid,
        id: "sheet-grid-#{slug}",
        presences: [peer]
      )

      :sys.get_state(view.pid)
      {:reductions, after_} = Process.info(view.pid, :reductions)
      after_ - before
    end

    [_warmup | moving] = for i <- 0..10, do: frame.("B#{i + 2}")
    [_warmup | static] = for _ <- 0..10, do: frame.("B12")

    assert peer_cursor(view, "B12") =~ "Bob"

    %{moving: median(moving), noop: median(static)}
  end

  defp median(samples), do: samples |> Enum.sort() |> Enum.at(div(length(samples), 2))

  # ── bystander read access ──────────────────────────────────────────────────

  test "a third anonymous mount reads the sheet unaffected by presence" do
    create_sheet!("sp-anon", %{"A1" => %{"v" => "hello"}})
    {_view1, _t1, _} = open_as!("sp-anon", "alice-id-001", "Alice")
    {_view2, t2, _} = open_as!("sp-anon", "bob-id-002", "Bob")
    render_hook(t2, "presence-meta", %{"active" => "C3", "selection" => "C3:D4"})

    # No connect params at all — the dev fallback identity (random user_id,
    # "User xxxx" name) mounts fine and reads the live grid + both peers.
    {:ok, view3, html3} = live(build_conn(), scoped_studio("/d/#{@dataset}/studio/sheet/sp-anon"))

    assert html3 =~ ~s(data-test-id="sheet-table")
    assert html3 =~ ~s(data-v="hello")

    eventually(fn ->
      html = render(view3)
      assert html =~ "Alice"
      assert html =~ "Bob"
    end)
  end
end
