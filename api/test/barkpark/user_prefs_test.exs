defmodule Barkpark.UserPrefsTest do
  @moduledoc "task-7d2a48dbf7e4bf34 — the context layer under UserPrefController."
  use Barkpark.DataCase, async: true

  import Barkpark.TenancyFixtures

  alias Barkpark.{Accounts, UserPrefs}

  @dataset "production"

  defp user! do
    {:ok, user} =
      Accounts.register_user(%{
        email: "ctx-#{System.unique_integer([:positive])}@example.com",
        password: "correct-horse-battery"
      })

    user
  end

  test "get/4 on an unset key returns nil" do
    ws = create_workspace!("ctx-#{System.unique_integer([:positive])}")
    assert UserPrefs.get(user!().id, ws.id, @dataset, "k") == nil
  end

  test "put/5 then get/4 round-trips" do
    ws = create_workspace!("ctx-#{System.unique_integer([:positive])}")
    user = user!()
    assert {:ok, pref} = UserPrefs.put(user.id, ws.id, @dataset, "k", %{"a" => 1})
    assert pref.value == %{"a" => 1}
    assert UserPrefs.get(user.id, ws.id, @dataset, "k") == %{"a" => 1}
  end

  test "put/5 is an upsert — a second call replaces, never appends" do
    ws = create_workspace!("ctx-#{System.unique_integer([:positive])}")
    user = user!()
    {:ok, _} = UserPrefs.put(user.id, ws.id, @dataset, "k", %{"a" => 1})
    {:ok, _} = UserPrefs.put(user.id, ws.id, @dataset, "k", %{"a" => 2})
    assert UserPrefs.get(user.id, ws.id, @dataset, "k") == %{"a" => 2}
  end

  test "delete/4 clears it, idempotently" do
    ws = create_workspace!("ctx-#{System.unique_integer([:positive])}")
    user = user!()
    {:ok, _} = UserPrefs.put(user.id, ws.id, @dataset, "k", %{"a" => 1})
    assert {:ok, 1} = UserPrefs.delete(user.id, ws.id, @dataset, "k")
    assert UserPrefs.get(user.id, ws.id, @dataset, "k") == nil
    assert {:ok, 0} = UserPrefs.delete(user.id, ws.id, @dataset, "k")
  end

  test "scoped independently by user, workspace, dataset and key" do
    ws_a = create_workspace!("ctx-a-#{System.unique_integer([:positive])}")
    ws_b = create_workspace!("ctx-b-#{System.unique_integer([:positive])}")
    user_a = user!()
    user_b = user!()

    {:ok, _} = UserPrefs.put(user_a.id, ws_a.id, @dataset, "k", %{"who" => "a-wsA"})
    {:ok, _} = UserPrefs.put(user_a.id, ws_b.id, @dataset, "k", %{"who" => "a-wsB"})
    {:ok, _} = UserPrefs.put(user_b.id, ws_a.id, @dataset, "k", %{"who" => "b-wsA"})
    {:ok, _} = UserPrefs.put(user_a.id, ws_a.id, "other_dataset", "k", %{"who" => "a-otherds"})
    {:ok, _} = UserPrefs.put(user_a.id, ws_a.id, @dataset, "other_key", %{"who" => "a-otherkey"})

    assert UserPrefs.get(user_a.id, ws_a.id, @dataset, "k") == %{"who" => "a-wsA"}
    assert UserPrefs.get(user_a.id, ws_b.id, @dataset, "k") == %{"who" => "a-wsB"}
    assert UserPrefs.get(user_b.id, ws_a.id, @dataset, "k") == %{"who" => "b-wsA"}
    assert UserPrefs.get(user_a.id, ws_a.id, "other_dataset", "k") == %{"who" => "a-otherds"}
    assert UserPrefs.get(user_a.id, ws_a.id, @dataset, "other_key") == %{"who" => "a-otherkey"}
  end

  test "a value over the 16KB cap is refused, and writes nothing" do
    ws = create_workspace!("ctx-#{System.unique_integer([:positive])}")
    user = user!()
    big = %{"blob" => String.duplicate("x", 20_000)}
    assert {:error, changeset} = UserPrefs.put(user.id, ws.id, @dataset, "k", big)
    assert "is too large" <> _ = errors_on(changeset).value |> List.first()
    assert UserPrefs.get(user.id, ws.id, @dataset, "k") == nil
  end

  # task-f88365602c49be57: the tag hashes the value's JSON with every object's
  # keys sorted, at any depth. 40 keys: a map of 33 or more is not kept in key
  # order, so only a real sort gives this JSON.
  test "etag/1 hashes the JSON with sorted keys, so one value has one tag anywhere" do
    keys = for n <- 1..40, do: "k#{String.pad_leading("#{n}", 2, "0")}"
    value = %{"z" => Map.new(keys, &{&1, 1}), "a" => [%{"y" => 1, "b" => 2}]}

    inner = Enum.map_join(keys, ",", &~s("#{&1}":1))
    json = ~s({"a":[{"b":2,"y":1}],"z":{#{inner}}})
    hex = :crypto.hash(:sha256, json) |> binary_part(0, 16) |> Base.encode16(case: :lower)

    assert UserPrefs.etag(value) == ~s("#{hex}")
    assert UserPrefs.etag(nil) == nil
  end

  # Vision's saved queries name a row by its "key" (`Desk.VisionSaved`): a
  # rename, an Update or a Delete changes that row only, under the lock.
  test "apply_list_op/5 :replace_by_key and :remove_by_key touch only the row with that key" do
    ws = create_workspace!("ctx-#{System.unique_integer([:positive])}")
    user = user!()
    a = %{"key" => "a", "title" => "A"}
    b = %{"key" => "b", "title" => "B"}
    {:ok, _} = UserPrefs.put(user.id, ws.id, @dataset, "q", %{"queries" => [a, b], "n" => 1})

    assert {:ok, %{"queries" => [%{"key" => "a", "title" => "A2"}, ^b], "n" => 1}} =
             UserPrefs.apply_list_op(
               user.id,
               ws.id,
               @dataset,
               "q",
               {:replace_by_key, "queries", %{"key" => "a", "title" => "A2"}, nil}
             )

    assert {:ok, %{"queries" => [%{"key" => "a", "title" => "A2"}]}} =
             UserPrefs.apply_list_op(
               user.id,
               ws.id,
               @dataset,
               "q",
               {:remove_by_key, "queries", "b", nil}
             )

    # No row with that key: the list is left as it was.
    assert {:ok, %{"queries" => [%{"key" => "a"}]}} =
             UserPrefs.apply_list_op(
               user.id,
               ws.id,
               @dataset,
               "q",
               {:replace_by_key, "queries", %{"key" => "zz", "title" => "Z"}, nil}
             )
  end

  test "apply_list_op/5 keyed ops on an unset key write nothing" do
    ws = create_workspace!("ctx-#{System.unique_integer([:positive])}")
    user = user!()

    for op <- [
          {:replace_by_key, "queries", %{"key" => "a"}, nil},
          {:remove_by_key, "queries", "a", nil}
        ] do
      assert {:ok, nil} = UserPrefs.apply_list_op(user.id, ws.id, @dataset, "unset", op)
    end

    assert UserPrefs.get(user.id, ws.id, @dataset, "unset") == nil
  end
end
