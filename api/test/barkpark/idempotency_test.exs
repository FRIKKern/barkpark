defmodule Barkpark.IdempotencyTest do
  use Barkpark.DataCase, async: true

  alias Barkpark.Idempotency
  alias Barkpark.Repo.IdempotencyStore.Key

  test "save receipts and existing claims use the same canonical bytes" do
    params = %{"z" => [1, %{"a" => 2}], "a" => nil}
    bytes = ~s({"m":[["a",null],["z",[1,{"m":[["a",2]]}]]]})
    expected = "v1:" <> Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)
    assert Idempotency.bound_scope("v1", params) == expected
    assert Barkpark.Content.RequestDigest.bound_scope("v1", params) == expected
  end

  describe "hash_key/4" do
    test "is deterministic for same inputs" do
      a = Idempotency.hash_key("k1", "tok", "POST", "/v1/data/mutate/production")
      b = Idempotency.hash_key("k1", "tok", "POST", "/v1/data/mutate/production")
      assert a == b
      assert byte_size(a) == 64
    end

    test "account keys bind tenant IDs and dataset even when the routed path is unchanged" do
      hash = fn actor -> Idempotency.hash_key("key", actor, "POST", "/same/path") end
      account = hash.({:user, "id", "workspace", "project", "dataset"})
      refute account == hash.("id")
      refute account == hash.({:user, "other", "workspace", "project", "dataset"})
      refute account == hash.({:user, "id", "other", "project", "dataset"})
      refute account == hash.({:user, "id", "workspace", "other", "dataset"})
      refute account == hash.({:user, "id", "workspace", "project", "other"})
    end

    test "differs when any input changes" do
      base = Idempotency.hash_key("k1", "tok", "POST", "/path")
      refute base == Idempotency.hash_key("k2", "tok", "POST", "/path")
      refute base == Idempotency.hash_key("k1", "tok2", "POST", "/path")
      refute base == Idempotency.hash_key("k1", "tok", "PUT", "/path")
      refute base == Idempotency.hash_key("k1", "tok", "POST", "/other")
    end
  end

  describe "store/lookup round-trip" do
    test "lookup returns :miss for unknown hash" do
      assert :miss = Idempotency.lookup("deadbeef")
    end

    test "store then lookup returns cached response" do
      hash = Idempotency.hash_key("k-store", "tok", "POST", "/p")
      headers = [{"content-type", "application/json"}, {"x-test", "1"}]

      Idempotency.store(hash, "mutation", 201, ~s({"ok":true}), headers)

      assert {:ok, cached} = Idempotency.lookup(hash)
      assert cached.status == 201
      assert cached.body == ~s({"ok":true})
      assert cached.headers["content-type"] == "application/json"
      assert cached.headers["x-test"] == "1"
    end
  end

  test "a late fault cannot release a replacement claim or settle its committed write" do
    hash = Idempotency.hash_key("late-fault", "tok", "POST", "/p")
    {:claimed, stale} = Idempotency.claim(hash, "mutation")
    old = DateTime.add(stale.inserted_at, -3600, :second)
    Repo.update_all(from(k in Key, where: k.key_hash == ^hash), set: [inserted_at: old])
    {:claimed, owner} = Idempotency.claim(hash, "mutation")

    Idempotency.settle_fault(stale, 500, "late", [])
    assert Repo.get!(Key, hash).state == "pending"
    Idempotency.hold(owner)
    assert {:ok, :marked} = Repo.transaction(&Idempotency.mark_committed/0)
    Idempotency.settle_fault(stale, 500, "late", [])
    assert {1, _} = Idempotency.complete(owner, 200, "owner", [])
    assert {:replay, %{status: 200, body: "owner"}} = Idempotency.claim(hash, "mutation")
  end

  describe "exact transaction facade" do
    test "delegates claim, completion, and receipt replay to the repository store" do
      hash = Idempotency.hash_key("exact", "principal", "POST", "/paper-ops")
      scope = "paper_ops:v1:fingerprint"
      receipt = %{"slug" => "paper", "rev" => 2}

      assert {:ok, :ok} =
               Repo.transaction(fn ->
                 assert :claimed = Idempotency.claim_exact(hash, scope)
                 Idempotency.complete_exact(hash, scope, receipt)
               end)

      assert {:ok, {:replay, ^receipt}} =
               Repo.transaction(fn -> Idempotency.claim_exact(hash, scope) end)
    end
  end

  describe "sweep/1" do
    test "removes rows older than TTL, keeps fresh rows" do
      fresh = Idempotency.hash_key("fresh", "tok", "POST", "/p")
      old = Idempotency.hash_key("old", "tok", "POST", "/p")

      Idempotency.store(fresh, "mutation", 200, "{}", [])
      Idempotency.store(old, "mutation", 200, "{}", [])

      # Backdate the "old" row by 48h
      backdated = DateTime.add(DateTime.utc_now(), -48 * 3600, :second)

      from(k in Key, where: k.key_hash == ^old)
      |> Repo.update_all(set: [inserted_at: backdated])

      removed = Idempotency.sweep()

      assert removed == 1
      assert :miss = Idempotency.lookup(old)
      assert {:ok, _} = Idempotency.lookup(fresh)
    end
  end
end
