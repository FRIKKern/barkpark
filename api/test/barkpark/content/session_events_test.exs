defmodule Barkpark.Content.SessionEventsTest do
  use Barkpark.DataCase, async: true
  alias Barkpark.Content
  alias Barkpark.Content.{Envelope, Sessions}

  setup do
    {:ok, _} =
      Content.upsert_blocks_doc("session", %{
        "slug" => "session-ev-test",
        "title" => "E",
        "status" => "open"
      })

    :ok
  end

  test "appends events in order with server ts" do
    assert {:ok, %{count: 1}} =
             Sessions.append_event("session-ev-test", "task-closed", %{"ref" => "task-abc"})

    assert {:ok, %{count: 2}} =
             Sessions.append_event("session-ev-test", "push", %{"note" => "pushed main"})

    doc = Content.get_blocks_doc("session-ev-test", "session", "production")
    [e1, e2] = doc.content["events"]
    assert e1["kind"] == "task-closed"
    assert e1["ref"] == "task-abc"
    assert {:ok, _, _} = DateTime.from_iso8601(e1["ts"])
    assert e2["kind"] == "push"
  end

  test "event and conversation updates stamp just their own field under the revision fence" do
    read = fn -> Content.get_blocks_doc("session-ev-test", "session", "production") end
    original = read.()
    assert {:ok, %{count: 1}} = Sessions.append_event("session-ev-test", "note")
    appended = read.()
    assert appended.rev != original.rev
    assert appended.field_revs == Map.put(original.field_revs, "events", appended.rev)

    assert {:ok, %{count: 1}} = Sessions.touch_conversation("session-ev-test", "c1")
    touched = read.()
    assert touched.rev != appended.rev
    assert touched.field_revs == Map.put(appended.field_revs, "conversations", touched.rev)

    result = touched |> Envelope.render() |> Envelope.with_field_revs(touched, :v0_2)
    assert result["_fieldRevs"]["events"] == appended.rev
    assert result["_fieldRevs"]["conversations"] == result["_rev"]
    assert result["_fieldRevs"]["title"] == original.rev
  end

  test "rejects unknown kinds" do
    assert {:error, :invalid_kind} =
             Sessions.append_event("session-ev-test", "deployed", %{})
  end

  test "unknown slug" do
    assert {:error, :not_found} = Sessions.append_event("session-nope", "note", %{})
  end

  # Review fix #1: append_event only ever reads "ref"/"note" out of `attrs` —
  # a caller-supplied "ts" (or any other stray key, e.g. an echoed prior
  # read payload) must never reach the stored event. Pins that the literal
  # `%{"ts" => DateTime.utc_now() |> ..., "kind" => kind}` base map is built
  # BEFORE any maybe_put, so a bogus "ts" in attrs has nowhere to land.
  test "a caller-supplied ts in attrs is ignored — ts is always server-minted" do
    bogus_ts = "1999-01-01T00:00:00Z"

    assert {:ok, %{count: 1}} =
             Sessions.append_event("session-ev-test", "note", %{
               "note" => "hi",
               "ts" => bogus_ts
             })

    doc = Content.get_blocks_doc("session-ev-test", "session", "production")
    [event] = doc.content["events"]

    refute event["ts"] == bogus_ts
    assert {:ok, stored_ts, _} = DateTime.from_iso8601(event["ts"])
    assert DateTime.diff(DateTime.utc_now(), stored_ts, :second) < 5
  end
end
