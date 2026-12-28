defmodule BarkparkWeb.SessionOpsLogMergeTest do
  @moduledoc """
  A session op goes on when the published session has only gained events or
  conversations since the draft was made. Entries from both rows are kept, each
  once, in time order. A known conversation touched again keeps its place and the
  latest `last_active`. Logs that differ in more than that, or a change to any
  other field, are a 409 and nothing is written.
  """
  use BarkparkWeb.ConnCase, async: true

  alias Barkpark.{Content, Repo}
  alias Barkpark.Content.{Document, Writer}

  @token "barkpark-test-ingest-token"
  @path "/v1/plugins/bulldocs/sessions"

  defp send_json(path, body) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> @token)
    |> put_req_header("content-type", "application/json")
    |> post(path, Jason.encode!(body))
  end

  defp para(id),
    do: %{
      "id" => id,
      "type" => "paragraph",
      "content" => [%{"type" => "text", "value" => "Prose #{id}."}]
    }

  defp upsert!(slug, attrs) do
    body = Map.merge(%{"slug" => slug, "title" => "S", "status" => "open"}, attrs)
    assert @path |> send_json(body) |> json_response(200)
  end

  # A session with one block, one event and one conversation before any draft.
  defp seed do
    slug = "session-log-merge-#{System.unique_integer([:positive])}"
    upsert!(slug, %{"blocks" => [para("a")]})
    log!(slug, "before")
    touch!(slug, "conv-before")
    slug
  end

  defp log!(slug, note) do
    resp = send_json("#{@path}/#{slug}/events", %{"kind" => "note", "note" => note})
    assert json_response(resp, 200)
  end

  defp touch!(slug, id, attrs \\ %{}) do
    body = Map.put(attrs, "conversation", id)
    resp = send_json("#{@path}/#{slug}/conversations", body)
    assert json_response(resp, 200)
  end

  defp append(slug, id),
    do: send_json("#{@path}/#{slug}/ops", %{"op" => "append-block", "block" => para(id)})

  defp append!(slug, id), do: slug |> append(id) |> json_response(200)

  defp row(id) do
    {:ok, doc} = Content.get_document(id, "session", "production")
    doc
  end

  defp draft(slug), do: row("drafts." <> slug)
  defp ids(doc), do: Enum.map(doc.content["blocks"], & &1["id"])
  defp notes(doc), do: Enum.map(doc.content["events"], & &1["note"])
  defp conversations(doc), do: Enum.map(doc.content["conversations"], & &1["id"])

  defp last_active(doc, id),
    do: Enum.find(doc.content["conversations"], &(&1["id"] == id))["last_active"]

  # A change no session route makes: write one log of a row directly.
  defp rewrite!(doc, field, fun) do
    content = Map.update!(doc.content, field, fun)

    doc
    |> Document.changeset(%{"content" => content, "rev" => Writer.generate_rev()})
    |> Repo.update!()
  end

  defp assert_refused(slug) do
    before = {draft(slug), row(slug)}
    error = slug |> append("refused") |> json_response(409) |> Map.fetch!("error")
    assert error["code"] == "conflict"
    assert {draft(slug), row(slug)} == before
    error
  end

  describe "entries were only added" do
    test "an event logged between two ops is in the draft" do
      slug = seed()
      append!(slug, "b")
      log!(slug, "between")
      published = row(slug)
      append!(slug, "c")

      assert ids(draft(slug)) == ~w(a b c)
      assert draft(slug).content["events"] == published.content["events"]
      assert notes(draft(slug)) == ~w(before between)
      assert row(slug) == published
    end

    test "a new conversation between two ops is in the draft" do
      slug = seed()
      append!(slug, "b")
      touch!(slug, "conv-between")
      append!(slug, "c")

      assert ids(draft(slug)) == ~w(a b c)
      assert conversations(draft(slug)) == ~w(conv-before conv-between)
      assert draft(slug).content["conversations"] == row(slug).content["conversations"]
    end

    test "the first event of a session is in the draft" do
      slug = "session-log-merge-#{System.unique_integer([:positive])}"
      upsert!(slug, %{"blocks" => [para("a")]})
      append!(slug, "b")
      log!(slug, "first")
      append!(slug, "c")
      assert notes(draft(slug)) == ["first"]
    end

    test "an event that is only in the draft is kept" do
      slug = seed()
      append!(slug, "b")
      log!("drafts." <> slug, "draft only")
      append!(slug, "c")

      assert ids(draft(slug)) == ~w(a b c)
      assert notes(draft(slug)) == ["before", "draft only"]
      assert notes(row(slug)) == ["before"]
    end

    test "entries from both rows are kept once each, in time order, op after op" do
      slug = seed()
      append!(slug, "b")
      log!(slug, "p1")
      log!("drafts." <> slug, "d1")
      log!(slug, "p2")
      touch!("drafts." <> slug, "conv-d")
      touch!(slug, "conv-p")
      append!(slug, "c")
      assert notes(draft(slug)) == ~w(before p1 d1 p2)
      assert conversations(draft(slug)) == ~w(conv-before conv-d conv-p)

      append!(slug, "d")
      assert notes(draft(slug)) == ~w(before p1 d1 p2)

      log!(slug, "p3")
      append!(slug, "e")
      assert notes(draft(slug)) == ~w(before p1 d1 p2 p3)
      assert conversations(draft(slug)) == ~w(conv-before conv-d conv-p)
      assert ids(draft(slug)) == ~w(a b c d e)
      assert notes(row(slug)) == ~w(before p1 p2 p3)
    end

    test "two events with the same time, one in each row, are both kept, op after op" do
      slug = seed()
      append!(slug, "b")
      log!(slug, "p1")
      log!("drafts." <> slug, "d1")
      ts = List.last(row(slug).content["events"])["ts"]
      rewrite!(draft(slug), "events", fn [a, d1] -> [a, %{d1 | "ts" => ts}] end)

      append!(slug, "c")
      assert Enum.sort(notes(draft(slug))) == ~w(before d1 p1)

      append!(slug, "d")
      log!(slug, "p2")
      append!(slug, "e")
      assert ["before", first, second, "p2"] = notes(draft(slug))
      assert Enum.sort([first, second]) == ~w(d1 p1)
      assert ids(draft(slug)) == ~w(a b c d e)
      assert notes(row(slug)) == ~w(before p1 p2)
    end
  end

  describe "the logs differ in more than added entries" do
    for side <- [:draft, :published], change <- [:edited, :removed] do
      @tag side: side, change: change
      test "an event #{change} in the #{side} row", %{side: side, change: change} do
        slug = seed()
        append!(slug, "b")
        doc = if side == :draft, do: draft(slug), else: row(slug)

        rewrite!(doc, "events", fn [event] ->
          if change == :edited, do: [%{event | "note" => "edited"}], else: []
        end)

        # Also with an addition beside it.
        assert_refused(slug)
        log!(slug, "later")
        assert_refused(slug)
      end
    end

    test "an event the draft took in and no longer has" do
      slug = seed()
      append!(slug, "b")
      log!(slug, "between")
      append!(slug, "c")
      rewrite!(draft(slug), "events", &Enum.drop(&1, -1))
      assert_refused(slug)
    end

    test "an event the draft took in and then edited" do
      slug = seed()
      append!(slug, "b")
      log!(slug, "between")
      append!(slug, "c")
      rewrite!(draft(slug), "events", fn [a, b] -> [a, %{b | "note" => "edited"}] end)
      assert_refused(slug)
    end

    test "an event the draft took in and then has twice" do
      slug = seed()
      append!(slug, "b")
      log!(slug, "between")
      append!(slug, "c")
      rewrite!(draft(slug), "events", fn [a, b] -> [a, b, b] end)
      assert_refused(slug)
    end

    test "events that changed places" do
      slug = seed()
      log!(slug, "second")
      append!(slug, "b")
      rewrite!(draft(slug), "events", &Enum.reverse/1)
      assert_refused(slug)
    end
  end

  describe "a known conversation touched again" do
    test "on the published session: the draft gets the new time, in the same place" do
      slug = seed()
      touch!(slug, "conv-second")
      append!(slug, "b")
      touch!(slug, "conv-before")
      published = row(slug)
      refute last_active(draft(slug), "conv-before") == last_active(published, "conv-before")
      append!(slug, "c")

      assert ids(draft(slug)) == ~w(a b c)
      assert conversations(draft(slug)) == ~w(conv-before conv-second)
      assert draft(slug).content["conversations"] == published.content["conversations"]
      assert row(slug) == published
    end

    test "on the draft: the draft keeps its time" do
      slug = seed()
      append!(slug, "b")
      touch!("drafts." <> slug, "conv-before")
      log = draft(slug).content["conversations"]
      append!(slug, "c")

      assert ids(draft(slug)) == ~w(a b c)
      assert draft(slug).content["conversations"] == log
    end

    test "on both: the latest time wins, whichever side has it" do
      slug = seed()
      append!(slug, "b")
      touch!("drafts." <> slug, "conv-before")
      touch!(slug, "conv-before")
      append!(slug, "c")
      assert last_active(draft(slug), "conv-before") == last_active(row(slug), "conv-before")

      touch!(slug, "conv-before")
      touch!("drafts." <> slug, "conv-before")
      latest = last_active(draft(slug), "conv-before")
      append!(slug, "d")
      assert last_active(draft(slug), "conv-before") == latest
      assert conversations(draft(slug)) == ["conv-before"]
      assert ids(draft(slug)) == ~w(a b c d)
    end

    test "after the draft took it in" do
      slug = seed()
      append!(slug, "b")
      touch!(slug, "conv-new")
      append!(slug, "c")
      touch!(slug, "conv-new")
      append!(slug, "d")

      assert ids(draft(slug)) == ~w(a b c d)
      assert conversations(draft(slug)) == ~w(conv-before conv-new)
      assert draft(slug).content["conversations"] == row(slug).content["conversations"]
    end

    test "beside entries both rows gained" do
      slug = seed()
      append!(slug, "b")
      touch!(slug, "conv-p")
      touch!("drafts." <> slug, "conv-d")
      touch!(slug, "conv-before")
      append!(slug, "c")
      assert conversations(draft(slug)) == ~w(conv-before conv-p conv-d)
      assert last_active(draft(slug), "conv-before") == last_active(row(slug), "conv-before")
    end

    test "with a new cwd is an edit" do
      slug = seed()
      append!(slug, "b")
      touch!(slug, "conv-before", %{"cwd" => "/work/other"})
      assert_refused(slug)
    end

    test "after the draft took it in and no longer has it" do
      slug = seed()
      append!(slug, "b")
      touch!(slug, "conv-new")
      append!(slug, "c")
      rewrite!(draft(slug), "conversations", &Enum.drop(&1, -1))
      touch!(slug, "conv-new")
      assert_refused(slug)
    end

    test "with a new cwd, after the draft took it in and no longer has it" do
      slug = seed()
      append!(slug, "b")
      touch!(slug, "conv-new", %{"cwd" => "/work/one"})
      append!(slug, "c")
      rewrite!(draft(slug), "conversations", &Enum.drop(&1, -1))
      touch!(slug, "conv-new", %{"cwd" => "/work/two"})
      assert_refused(slug)
    end

    test "with a last_active that cannot be read" do
      slug = seed()
      append!(slug, "b")
      rewrite!(draft(slug), "conversations", fn [c] -> [%{c | "last_active" => "soon"}] end)
      assert_refused(slug)
    end

    test "beside an entry without an id" do
      slug = seed()
      rewrite!(row(slug), "conversations", fn [c] -> [c, Map.delete(c, "id")] end)
      append!(slug, "b")
      touch!(slug, "conv-before")
      assert_refused(slug)
    end

    test "beside an id that is there twice" do
      slug = seed()
      rewrite!(row(slug), "conversations", fn [c] -> [c, c] end)
      append!(slug, "b")
      touch!(slug, "conv-new")
      assert_refused(slug)
    end
  end

  describe "another field changed too" do
    test "an event and the status" do
      slug = seed()
      append!(slug, "b")
      log!(slug, "between")
      upsert!(slug, %{"status" => "closed"})
      assert_refused(slug)
    end

    test "the session was published again between the ops" do
      slug = seed()
      append!(slug, "b")
      upsert!(slug, %{"blocks" => [para("a"), para("x")]})
      log!(slug, "after")
      assert_refused(slug)
    end
  end

  test "the refusal says how to go on with the draft, and that works" do
    slug = seed()
    append!(slug, "b")
    upsert!(slug, %{"blocks" => [para("a"), para("x")]})

    error = assert_refused(slug)
    assert error["message"] =~ "the draft is kept"
    assert error["hint"] =~ "#{@path}/drafts.#{slug}/ops"
    refute error["hint"] =~ "discard"
    assert error["hint"] =~ "do not take in new events"
    assert error["hint"] =~ "Publishing the draft does"
    assert error["hint"] =~ "refused if the published session has another checkpoint"
    refute error["hint"] =~ "replaces"

    append!("drafts." <> slug, "c")
    assert ids(draft(slug)) == ~w(a b c)
    assert ids(row(slug)) == ~w(a x)

    # What the hint says about publishing holds.
    assert {:error, {:session_conflict, _}} =
             Content.publish_document(slug, "session", "production")

    assert ids(row(slug)) == ~w(a x)
  end
end
