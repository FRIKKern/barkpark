defmodule Barkpark.Media.RenderSlotsTest do
  @moduledoc """
  The node-wide cap on first-request image renders (#23095): renders past the
  cap wait in order, give up after `:wait_ms` with `{:error, :render_busy}`,
  and a holder or waiter that dies frees its slot or its place without running
  its `after`.

  No test sleeps for a guessed time: holders block on a message from the test,
  and the one wait (`await_stats/1`) polls the limiter's own counts until they
  match or a 5 s bound passes.

  `async: false`: the limiter is one named process and its limit is app env.
  """
  use ExUnit.Case, async: false

  alias Barkpark.Media.RenderSlots

  setup do
    original = Application.get_env(:barkpark, RenderSlots)

    on_exit(fn ->
      case original do
        nil -> Application.delete_env(:barkpark, RenderSlots)
        val -> Application.put_env(:barkpark, RenderSlots, val)
      end
    end)

    assert %{held: 0, waiting: 0} = RenderSlots.stats()
    :ok
  end

  defp configure(opts), do: Application.put_env(:barkpark, RenderSlots, opts)

  # A process that takes a slot through `run/1`, tells the test, and holds it
  # until told `:release` (or until it is killed).
  defp hold_slot do
    test = self()

    pid =
      spawn(fn ->
        RenderSlots.run(fn ->
          send(test, {:holding, self()})

          receive do
            :release -> :ok
          end
        end)

        send(test, {:released, self()})
      end)

    assert_receive {:holding, ^pid}, 5_000
    pid
  end

  defp await_stats(expected, deadline \\ System.monotonic_time(:millisecond) + 5_000) do
    stats = RenderSlots.stats()

    cond do
      stats == expected ->
        :ok

      System.monotonic_time(:millisecond) > deadline ->
        flunk("render slots stayed #{inspect(stats)}, expected #{inspect(expected)}")

      true ->
        receive do
        after
          5 -> await_stats(expected, deadline)
        end
    end
  end

  test "past the cap a render answers busy at once when it may not wait" do
    configure(max_concurrent: 1, wait_ms: 0)
    holder = hold_slot()

    assert RenderSlots.run(fn -> flunk("must not render past the cap") end) ==
             {:error, :render_busy}

    send(holder, :release)
    assert_receive {:released, ^holder}, 5_000
    assert RenderSlots.stats() == %{held: 0, waiting: 0}
    assert RenderSlots.run(fn -> :rendered end) == :rendered
  end

  test "the cap is configurable: two slots admit two renders, the third waits" do
    configure(max_concurrent: 2, wait_ms: 0)
    a = hold_slot()
    b = hold_slot()
    assert RenderSlots.stats() == %{held: 2, waiting: 0}
    assert RenderSlots.run(fn -> :rendered end) == {:error, :render_busy}

    for pid <- [a, b], do: send(pid, :release)
    await_stats(%{held: 0, waiting: 0})
  end

  test "a waiter gets the slot when the holder releases it, in arrival order" do
    configure(max_concurrent: 1, wait_ms: 60_000)
    holder = hold_slot()

    first = Task.async(fn -> RenderSlots.run(fn -> :first end) end)
    await_stats(%{held: 1, waiting: 1})
    second = Task.async(fn -> RenderSlots.run(fn -> :second end) end)
    await_stats(%{held: 1, waiting: 2})

    send(holder, :release)
    assert Task.await(first, 5_000) == :first
    assert Task.await(second, 5_000) == :second
    assert RenderSlots.stats() == %{held: 0, waiting: 0}
  end

  test "a waiter that waits out :wait_ms answers busy and leaves the queue" do
    configure(max_concurrent: 1, wait_ms: 50)
    holder = hold_slot()

    assert RenderSlots.run(fn -> flunk("must not render") end) == {:error, :render_busy}
    assert RenderSlots.stats() == %{held: 1, waiting: 0}

    send(holder, :release)
    assert_receive {:released, ^holder}, 5_000
    assert RenderSlots.stats() == %{held: 0, waiting: 0}
  end

  test "a waiter whose time ran out is answered busy, not granted the slot freed after it" do
    configure(max_concurrent: 1, wait_ms: 50)
    holder = hold_slot()
    server = Process.whereis(RenderSlots)

    test = self()
    spawn(fn -> send(test, {:waiter, RenderSlots.run(fn -> :rendered end)}) end)
    await_stats(%{held: 1, waiting: 1})

    # Freeze the limiter, free the slot (its :DOWN queues), then let the
    # waiter's timer fire (its :expire queues behind the :DOWN). On resume the
    # :DOWN frees the slot first, while the waiter is still in the queue.
    :ok = :sys.suspend(server)
    Process.exit(holder, :kill)
    await_mailbox(server, 2)
    :ok = :sys.resume(server)

    assert_receive {:waiter, {:error, :render_busy}}, 5_000
    await_stats(%{held: 0, waiting: 0})
    assert RenderSlots.run(fn -> :next end) == :next
  end

  # Wait until `pid` holds `n` messages, or 5 s pass.
  defp await_mailbox(pid, n, deadline \\ System.monotonic_time(:millisecond) + 5_000) do
    {:message_queue_len, len} = Process.info(pid, :message_queue_len)

    cond do
      len >= n ->
        :ok

      System.monotonic_time(:millisecond) > deadline ->
        flunk("the limiter holds #{len} messages, expected #{n}")

      true ->
        receive do
        after
          5 -> await_mailbox(pid, n, deadline)
        end
    end
  end

  test "a holder killed mid-render frees its slot to the next waiter" do
    configure(max_concurrent: 1, wait_ms: 60_000)
    holder = hold_slot()

    waiter = Task.async(fn -> RenderSlots.run(fn -> :after_crash end) end)
    await_stats(%{held: 1, waiting: 1})

    # :kill skips the holder's `after`: only the monitor can free the slot.
    Process.exit(holder, :kill)
    assert Task.await(waiter, 5_000) == :after_crash
    assert RenderSlots.stats() == %{held: 0, waiting: 0}
  end

  test "a waiter killed in the queue never takes a slot" do
    configure(max_concurrent: 1, wait_ms: 60_000)
    holder = hold_slot()

    waiter = spawn(fn -> RenderSlots.run(fn -> :never end) end)
    await_stats(%{held: 1, waiting: 1})
    Process.exit(waiter, :kill)
    await_stats(%{held: 1, waiting: 0})

    send(holder, :release)
    assert_receive {:released, ^holder}, 5_000
    assert RenderSlots.stats() == %{held: 0, waiting: 0}
  end

  test "a render that raises gives its slot back" do
    configure(max_concurrent: 1, wait_ms: 0)

    assert_raise RuntimeError, fn -> RenderSlots.run(fn -> raise "decode failed" end) end
    assert RenderSlots.stats() == %{held: 0, waiting: 0}
    assert RenderSlots.run(fn -> :next end) == :next
  end

  test "max_concurrent 0 turns the cap off" do
    configure(max_concurrent: 0, wait_ms: 0)
    assert RenderSlots.run(fn -> RenderSlots.run(fn -> :nested end) end) == :nested
    assert RenderSlots.stats() == %{held: 0, waiting: 0}
  end

  test "the default limit is the scheduler count, and Retry-After defaults to 5 s" do
    configure([])
    assert RenderSlots.limit() == System.schedulers_online()
    assert RenderSlots.retry_after_s() == 5

    configure(retry_after_s: 9)
    assert RenderSlots.retry_after_s() == 9
  end

  test "BARKPARK_MEDIA_RENDER_CONCURRENCY and _WAIT_MS apply where app config names no value" do
    var = "BARKPARK_MEDIA_RENDER_CONCURRENCY"
    wait_var = "BARKPARK_MEDIA_RENDER_WAIT_MS"
    originals = Map.new([var, wait_var], &{&1, System.get_env(&1)})

    on_exit(fn ->
      for {name, value} <- originals,
          do: if(value, do: System.put_env(name, value), else: System.delete_env(name))
    end)

    System.put_env(var, " 1 ")
    System.put_env(wait_var, "0")
    configure([])
    assert RenderSlots.limit() == 1

    holder = hold_slot()
    assert RenderSlots.run(fn -> :rendered end) == {:error, :render_busy}

    configure(max_concurrent: 3)
    assert RenderSlots.limit() == 3

    System.put_env(var, "many")
    configure([])
    assert RenderSlots.limit() == System.schedulers_online()

    send(holder, :release)
    assert_receive {:released, ^holder}, 5_000
  end
end
