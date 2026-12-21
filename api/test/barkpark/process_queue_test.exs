defmodule Barkpark.ProcessQueueTest do
  use ExUnit.Case, async: true

  alias Barkpark.ProcessQueue

  test "take returns the items in push order and empties the queue" do
    for i <- 1..1_000, do: ProcessQueue.push(:pq_order, i)

    assert ProcessQueue.take(:pq_order) == Enum.to_list(1..1_000)
    assert ProcessQueue.take(:pq_order) == []
    assert Process.get(:pq_order) == nil
  end

  test "the process dictionary holds a reference, not the items" do
    big = String.duplicate("x", 10_000) |> String.to_charlist()
    for _ <- 1..100, do: ProcessQueue.push(:pq_small, big)

    assert is_reference(Process.get(:pq_small))
    assert :erts_debug.flat_size(Process.get()) < 1_000
    assert length(ProcessQueue.take(:pq_small)) == 100
  end

  test "peek reads the items in push order and leaves them queued" do
    assert ProcessQueue.peek(:pq_peek) == []
    ProcessQueue.push(:pq_peek, :a)
    ProcessQueue.push(:pq_peek, :b)

    assert ProcessQueue.peek(:pq_peek) == [:a, :b]
    assert ProcessQueue.take(:pq_peek) == [:a, :b]
  end

  test "no table exists until something is pushed" do
    assert ProcessQueue.drop(:pq_lazy) == :ok
    assert ProcessQueue.take(:pq_lazy) == []
    assert Process.get(:pq_lazy) == nil
  end

  test "drop discards the items and frees the table" do
    ProcessQueue.push(:pq_drop, :a)
    tid = Process.get(:pq_drop)

    assert ProcessQueue.drop(:pq_drop) == :ok
    assert Process.get(:pq_drop) == nil
    assert :ets.info(tid) == :undefined
    assert ProcessQueue.take(:pq_drop) == []
    assert ProcessQueue.drop(:pq_drop) == :ok
  end

  test "queues under different keys are independent" do
    ProcessQueue.push(:pq_a, 1)
    ProcessQueue.push(:pq_b, 2)
    ProcessQueue.push(:pq_a, 3)

    assert ProcessQueue.take(:pq_b) == [2]
    assert ProcessQueue.take(:pq_a) == [1, 3]
  end

  test "another process cannot read the queue" do
    ProcessQueue.push(:pq_private, :secret)
    tid = Process.get(:pq_private)

    task =
      Task.async(fn ->
        try do
          :ets.tab2list(tid)
        rescue
          ArgumentError -> :denied
        end
      end)

    assert Task.await(task) == :denied
    assert ProcessQueue.take(:pq_private) == [:secret]
  end
end
