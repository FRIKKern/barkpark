defmodule BarkparkWeb.GraphController.CorpusAdmission do
  @moduledoc """
  The concurrent-derivation cap in front of `GET /v1/graph`
  (`BarkparkWeb.GraphController.graph_corpus/2`): ETS slots in the core
  `Barkpark.Content.Graph.CorpusSlots` table, refused fast past the cap.
  Split out of `GraphController` unchanged (decision 0021).
  """

  # THIRD ceiling, and the only one that protects the BOX rather than the
  # payload: a CONCURRENT-DERIVATION CAP.
  #
  # One corpus derivation is cheap in statements and expensive in wall time (it
  # holds a pool connection across every type's document page). During the
  # 2026-07-28 storm `graph_corpus/2` was the top application crash frame in
  # guerrilla's journal — 9,566 frames that day — because concurrent static-site
  # builds each asked for the whole corpus at once, exhausted `POOL_SIZE=10`
  # (config/runtime.exs) and 500-ed UNRELATED requests ("Sent 500 in 32003ms").
  # Denying the route to public-read tokens accidentally shed that load; this
  # slice re-admits the route, so the shedding has to become deliberate.
  #
  # Beyond the cap the request is REFUSED FAST (503 + Retry-After) instead of
  # queueing on the DB pool: a shed request costs one ETS lookup, a queued one
  # costs a connection every other route also needs. Slots are ETS rows keyed by
  # a ref and carrying {owner_pid, deadline}; every acquire first sweeps rows
  # whose OWNER DIED, so a slot cannot leak even if a request process is killed
  # mid-derivation (`after` covers every ordinary exit AND every raise).
  #
  # The ACQUIRE path's saturation races resolve toward REFUSAL, never toward
  # over-admission: the row is inserted BEFORE `:ets.info(:size)` is read, so the
  # latest admitter necessarily counts itself and every racer, sees cap+1 and
  # backs out. Two racers can both back out; at saturation shedding is the
  # intended behaviour, so a spurious 503 is the safe error.
  #
  # THAT CLAIM HELD FOR ACQUIRE AND DID NOT HOLD FOR THE TTL SWEEP. The sweep
  # also reaped rows whose `deadline` had passed, and a deadline is a wall-time
  # GUESS about whether a derivation has finished, not a fact about it. A
  # derivation outliving @graph_corpus_slot_ttl_ms had its row deleted while its
  # owner was still alive and still holding the pool connection this cap exists
  # to protect — and because every acquire sweeps first, an ARRIVING request
  # performed that reap on the live holders' behalf and was then admitted over
  # the cap. It refilled without limit (effective concurrency ~
  # ceil(duration / TTL) x cap) and it was self-amplifying: extra admissions
  # lengthen every derivation, which crosses the TTL more often. Fail-open in
  # the only regime where the cap matters. The deadline arm is now GONE; the
  # deadline itself stays on the row as diagnostic data.
  # The table itself is CORE (`Barkpark.Content.Graph.CorpusSlots`), created at
  # boot by `Barkpark.Application.start/2` so it exists with every plugin off.
  @graph_corpus_slots Barkpark.Content.Graph.CorpusSlots.table()
  @graph_corpus_max_concurrency 4
  @graph_corpus_slot_ttl_ms 60_000

  # WHEN a shed client should come back. This header used to say `1`, which was
  # not derived from anything: a slot is held for a whole derivation, and at
  # SATURATION a derivation is an order of magnitude longer than one second.
  #
  # MEASURED on guerrilla (live, token-carrying, 2026-08-22): one derivation is
  # 2.45 / 2.80 / 3.36s serial-warm; FOUR concurrent — the cap — hold their
  # slots 10.18 / 10.38 / 10.57 / 10.76s. So every shed inside a saturated
  # window is answered ~10s before capacity actually exists.
  #
  # THAT NUMBER IS LOAD-BEARING, not cosmetic: `retry-after: 1` is what a
  # retrying client obeys. search-starter's SSR landing retries a 503 twice
  # (`templates/search-starter/lib/bp-fetch.ts`), so under a saturated cap all
  # three of its attempts landed at t+0.31s / t+1.44s / t+3.58s — every one of
  # them inside the 10.2s hold, every one shed — it then rendered an EMPTY
  # `bp-doc-id`, and the deploy HEALTH gate correctly refused to switch
  # (`deploy/site-deploy-node.sh` health_gate_node, which does NOT retry an
  # empty marker). The cap protected the box by failing every concurrent
  # deploy's health probe. See `stw10-backlog-flagship-health-pool`.
  #
  # The value must therefore OUTLAST a saturated derivation, with headroom over
  # the 10.8s worst case measured above. Clients clamp it (the SDK's
  # MAX_RATE_LIMIT_BACKOFF_MS, bp-fetch's MAX_RETRY_AFTER_MS), so it is advice a
  # caller is free to bound — it is not a promise to block for this long.
  @graph_corpus_retry_after_seconds 12

  # ─── corpus admission cap (see the @graph_corpus_max_concurrency comment) ──

  @doc "Takes a slot: `{:ok, ref}`, or `:busy` past the cap."
  def acquire do
    # NO lazy `:ets.new` here. The table is created once from
    # `Barkpark.Application.start/2` via the core
    # `Barkpark.Content.Graph.CorpusSlots.init/0`; a request-path create would hand ownership
    # of the bound to a transient request process, and the bound would die (and
    # silently RESET) with it. If the table is somehow absent the `rescue` below
    # sheds rather than 500s.
    sweep_graph_corpus_slots()

    ref = make_ref()
    deadline = System.monotonic_time(:millisecond) + @graph_corpus_slot_ttl_ms
    :ets.insert(@graph_corpus_slots, {ref, self(), deadline})

    if :ets.info(@graph_corpus_slots, :size) > max_concurrency() do
      :ets.delete(@graph_corpus_slots, ref)
      emit_graph_corpus_refused()
      :busy
    else
      {:ok, ref}
    end
  rescue
    # The table is created at application boot and never deleted, so this arm is
    # unreachable in a running system. It exists so that a bookkeeping accident
    # can never become a 500 on a read route: with no table there is no bound,
    # and an UNBOUNDED corpus derivation is the failure this cap was built to
    # prevent — so the safe answer is to shed, exactly as saturation races do.
    ArgumentError -> :busy
  end

  # The ONLY consumer of the row's `deadline`, and the accepted answer to the
  # capacity loss recorded on `sweep_graph_corpus_slots/0` below: a slot held by
  # an alive-but-wedged holder is now VISIBLE rather than bounded. Every refused
  # acquire says how many slots are held and how long the OLDEST has been held,
  # so an operator can tell a saturated cap (ages in seconds, ages that move)
  # from a wedged one (ages in minutes, ages that only grow) without reaching
  # into the ETS table. Age is derived from the row's deadline, which is stamped
  # at acquire as `now + @graph_corpus_slot_ttl_ms`.
  defp emit_graph_corpus_refused do
    now = System.monotonic_time(:millisecond)

    oldest_age_ms =
      @graph_corpus_slots
      |> :ets.tab2list()
      |> Enum.map(fn {_ref, _pid, deadline} -> now - deadline + @graph_corpus_slot_ttl_ms end)
      |> Enum.max(fn -> 0 end)

    :telemetry.execute(
      [:barkpark, :graph_corpus, :slot, :refused],
      %{slots: :ets.info(@graph_corpus_slots, :size), oldest_holder_age_ms: oldest_age_ms},
      %{cap: max_concurrency()}
    )
  end

  @doc "Frees the slot `acquire/0` handed out. Never raises."
  def release(ref) do
    :ets.delete(@graph_corpus_slots, ref)
  rescue
    # Runs from an `after` clause, i.e. AFTER the response was sent. Raising
    # here would crash the request process for a slot that no longer exists.
    ArgumentError -> :ok
  end

  # Reap slots whose owner DIED, and only those. Liveness is a fact about the
  # holder; the row's deadline is not, so it is diagnostic data here and nothing
  # more (see the @graph_corpus_max_concurrency comment for the over-admission
  # the deadline arm caused).
  #
  # WHY DEAD-ONLY LOSES NOTHING. `graph_corpus/2` wraps the derivation in a
  # lexical `try/after`, and `after` runs on an ordinary return, on a raise, on
  # a throw and on an in-process `exit/1` — so a 15s DBConnection timeout
  # releases its own slot without any sweep. What `after` does NOT cover is an
  # exit signal delivered from ANOTHER process to this untrapping one — `:kill`
  # is the un-trappable case, but `Process.exit(pid, :shutdown)` skips `after`
  # just the same. Every one of those leaves the owner DEAD, which is exactly
  # what this arm reclaims: it is load-bearing and must survive.
  #
  # THE TRADE, stated rather than discovered under review: an alive-but-wedged
  # holder now keeps its slot until it finishes, so a permanently stuck
  # derivation costs one slot of capacity for its lifetime. That is fail-CLOSED
  # capacity loss — the cap sheds a little more than strictly necessary — and it
  # matches this cap's own doctrine that at saturation a spurious 503 is the
  # safe error. Nothing in api/config bounds handler wall time, so the previous
  # behaviour was not "reclaiming stuck work": it was cancelling the bound on
  # HEALTHY long derivations. Killing a wedged owner is a different mechanism
  # with real blast radius (a broken connection instead of a clean 503) and is
  # deliberately NOT done here (filed: acpc-bl-graph-slot-wedged-live-holder).
  #
  # THAT FILING IS NOW RESOLVED, AND THE ANSWER IS: ACCEPT THE CAPACITY LOSS.
  # The kill-bound is not built, for three reasons, recorded here so the next
  # reader does not re-open the trade from the symptom alone:
  #
  #   1. It is a DIFFERENT MECHANISM, not a tighter version of this one. Every
  #      other arm of this cap answers a shed client with a clean 503 and a
  #      `retry-after`; `Process.exit(pid, :kill)` answers an in-flight client
  #      with a broken connection. And because `after` does not run on a kill,
  #      the sweep would have to delete the row itself — so the sweep stops
  #      being a reader of facts about holders and becomes a writer that acts on
  #      a wall-time GUESS, which is exactly the property that made the deleted
  #      deadline arm fail open.
  #
  #   2. ONLY ONE HALF OF A WEDGE IS EVEN UNBOUNDED, and it has no observed
  #      instance. A DB-bound derivation is self-limiting: Ecto's per-query
  #      default raises DBConnection.ConnectionError at 15s and `after` runs on
  #      a raise, so the slot frees itself with no sweep at all (proven by
  #      `graph_corpus_slot_wedge_acceptance_test.exs`). What is unbounded is the
  #      in-memory node/edge dedup — `List.flatten |> Enum.uniq_by` over the
  #      derived documents — which is pure BEAM work with no timeout in front of
  #      it, and nothing in api/config bounds handler wall time (`queue_target`
  #      appears once in the whole api tree, in `config/test.exs`; Bandit's
  #      `read_timeout` gates reading request BYTES, not handler execution). We
  #      have no production or CI report of that phase actually wedging — the
  #      2026-07-28 storm was pool exhaustion, i.e. the DB half. Building a kill
  #      path against a failure mode nobody has seen buys a real blast radius
  #      with a hypothetical.
  #
  #   3. The honest remedy for capacity loss is OBSERVABILITY, not a guess.
  #      There was no way to see this cap's occupancy from outside; there is now
  #      (`emit_graph_corpus_refused/0` above). If a wedge is ever observed —
  #      `oldest_holder_age_ms` climbing past minutes while `slots` sits at the
  #      cap — reopen this with the evidence, and set any TTL well clear of the
  #      32003ms storm request so a healthy slow derivation is never reaped.
  defp sweep_graph_corpus_slots do
    for {ref, pid, _deadline} <- :ets.tab2list(@graph_corpus_slots),
        not Process.alive?(pid) do
      :ets.delete(@graph_corpus_slots, ref)
    end

    :ok
  end

  @doc "The concurrency cap, config-overridable for tests only."
  def max_concurrency,
    do:
      Application.get_env(
        :barkpark,
        :graph_corpus_max_concurrency,
        @graph_corpus_max_concurrency
      )

  @doc "The `retry-after` a shed client is told."
  def retry_after_seconds,
    do:
      Application.get_env(
        :barkpark,
        :graph_corpus_retry_after_seconds,
        @graph_corpus_retry_after_seconds
      )
end
