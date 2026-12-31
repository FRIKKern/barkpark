defmodule BarkparkWeb.Studio.PaperKeepMineHistoryTest do
  @moduledoc """
  A and B have one paper open. B saves; A's save is refused as a conflict, and
  A presses "Keep mine", which sends A's words again at B's revision with
  `keep_mine: true`. B's words are then no longer in the paper, and the canvas
  autosave that stored them left no revision, so "Keep mine" stores them in
  the paper's history in the same transaction, or does not save at all.

  Everything runs through the LiveView and the real tables. The history
  failures are raised by a trigger on `revisions`, inside the sandbox
  transaction (`async: false`: `CREATE TRIGGER` locks the table).
  """
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest

  alias Barkpark.{Content, Repo}
  alias Barkpark.Content.Revision
  alias Barkpark.PortableDoc.TableEditing

  @dataset "production"
  @slug "2026-12-31-keep-mine-history"
  @said "This edit was not saved. Your text is still here."
  @table %{
    "id" => "table",
    "type" => "table",
    "rows" => [%{"cells" => [%{"content" => [%{"type" => "text", "value" => "Cell"}]}]}]
  }
  @section %{
    "id" => "sec",
    "type" => "section",
    "title" => "Pricing",
    "blocks" => [%{"id" => "sec-h", "type" => "heading", "level" => 2, "text" => "Pricing"}]
  }

  setup do
    prev = System.get_env("BARKPARK_PAPER_CANVAS")
    System.put_env("BARKPARK_PAPER_CANVAS", "1")

    on_exit(fn ->
      if prev,
        do: System.put_env("BARKPARK_PAPER_CANVAS", prev),
        else: System.delete_env("BARKPARK_PAPER_CANVAS")
    end)

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "paper",
          "title" => "Papers",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    blocks =
      for {id, text} <- [{"p-one", "First."}, {"p-two", "Second."}] do
        %{"id" => id, "type" => "paragraph", "content" => [%{"type" => "text", "value" => text}]}
      end ++ [@table, @section]

    {:ok, _paper} =
      Content.upsert_paper(
        Barkpark.LabelFixtures.paper_attrs(%{slug: @slug, dataset: @dataset, blocks: blocks})
      )

    :ok
  end

  defp studio(conn) do
    {:ok, view, _html} = live(conn, scoped_studio("/d/#{@dataset}/studio/paper/#{@slug}"))
    view
  end

  defp reader(conn) do
    raw = "keep-mine-#{System.unique_integer([:positive])}"
    workspace_id = Barkpark.TenancyFixtures.default_workspace_id!()
    rights = ["read", "write", "publish"]
    {:ok, _} = Barkpark.Auth.create_token(raw, "keep-mine", @dataset, rights, workspace_id)

    {:ok, view, _html} =
      conn |> Plug.Test.init_test_session(%{"api_token" => raw}) |> live("/papers/#{@slug}")

    render_click(view, "paper-toggle-edit", %{})
    view
  end

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns
  defp rev(view), do: assigns(view).paper_rev

  defp content(text), do: [%{"type" => "text", "value" => text}]

  # One canvas batch, as the browser sends it. Answers the server's reply.
  defp save(view, id, text, rev, extra \\ %{}) do
    op = %{"op" => "patch-block", "id" => id, "patch" => %{"content" => content(text)}}

    params =
      Map.merge(
        %{
          "ops" => [op],
          "request_id" => Ecto.UUID.generate(),
          "if_rev" => rev
        },
        extra
      )

    render_hook(view, "paper-ops", params)
    assert_reply(view, reply)
    reply
  end

  # The cell edit both writers make: `text` in the table's only cell.
  defp save_cell(view, text, rev, extra \\ %{}) do
    {:ok, projection} = TableEditing.project(@table)
    cell = %{"area" => "body", "row" => 0, "column" => 0, "content" => content(text)}

    params =
      Map.merge(
        %{
          "op" => "patch-table-cells",
          "id" => "table",
          "shape" => projection.shape,
          "cells" => [cell],
          "request_id" => Ecto.UUID.generate(),
          "if_rev" => rev
        },
        extra
      )

    render_hook(view, "paper-op", params)
    assert_reply(view, reply)
    reply
  end

  defp text_of(blocks, id) do
    %{"content" => [%{"value" => value} | _]} = Enum.find(blocks, &(&1["id"] == id))
    value
  end

  defp stored(id), do: text_of(Content.get_public_paper(@slug, @dataset).content["blocks"], id)

  defp history do
    Repo.all(from(r in Revision, where: r.doc_id == ^@slug and r.type == "paper"))
  end

  defp history_with(text),
    do: Enum.filter(history(), &(text_of(&1.content["blocks"], "p-one") == text))

  # B saves both paragraphs, A is refused: the revision A is shown is B's.
  defp conflict(a, b) do
    base = rev(a)
    assert %{saved: true, rev: b_rev} = save(b, "p-one", "B wrote this.", base)
    assert %{saved: true, rev: b_rev} = save(b, "p-two", "And B wrote that.", b_rev)
    assert %{saved: false, conflict: true, current_rev: ^b_rev} = save(a, "p-one", "A's.", base)
    b_rev
  end

  defp fail_history!(raise_sql) do
    Repo.query!("""
    CREATE OR REPLACE FUNCTION bp_test_fail_revision() RETURNS trigger AS $fn$
    BEGIN
      #{raise_sql};
    END;
    $fn$ LANGUAGE plpgsql
    """)

    Repo.query!("""
    CREATE TRIGGER bp_test_fail_revision_trg
    BEFORE INSERT ON revisions
    FOR EACH ROW EXECUTE FUNCTION bp_test_fail_revision()
    """)
  end

  for editor <- [:studio, :reader] do
    describe "Keep mine in the #{editor}" do
      setup %{conn: conn} do
        a = if unquote(editor) == :studio, do: studio(conn), else: reader(conn)
        {:ok, a: a, b: studio(conn)}
      end

      test "B's whole paper is in the history, once, also when the press is sent twice",
           %{a: a, b: b} do
        b_rev = conflict(a, b)
        assert history_with("B wrote this.") == []

        press = %{"request_id" => Ecto.UUID.generate(), "keep_mine" => true}
        assert %{saved: true} = first = save(a, "p-one", "A's.", b_rev, press)
        assert stored("p-one") == "A's."

        assert [kept] = history_with("B wrote this.")
        assert text_of(kept.content["blocks"], "p-two") == "And B wrote that."
        assert kept.content["rev"] == b_rev
        # Nobody recorded who wrote the replaced words; A did not.
        assert {kept.actor_user_id, kept.actor_id, kept.actor_label} == {nil, nil, nil}

        assert %{saved: true, replayed: true, rev: rev} = save(a, "p-one", "A's.", b_rev, press)
        assert rev == first.rev
        assert [_only] = history_with("B wrote this.")
      end

      # A refused row (a constraint) and a database error end the same way.
      for {name, raise_sql} <- [
            {"is refused",
             "RAISE foreign_key_violation USING CONSTRAINT = 'revisions_workspace_id_fkey'"},
            {"fails", "RAISE EXCEPTION 'bp_test: history is down'"}
          ] do
        test "B's words stay when the history row #{name}, and A is told", %{a: a, b: b} do
          b_rev = conflict(a, b)
          fail_history!(unquote(raise_sql))

          press = %{"request_id" => Ecto.UUID.generate(), "keep_mine" => true}
          reply = save(a, "p-one", "A's.", b_rev, press)

          assert %{saved: false, rejected: "history_not_saved", reason: @said} = reply
          assert reply.request_id == press["request_id"]
          assert assigns(a).flash["error"] == @said
          assert assigns(a).save_status == "Save failed"
          assert stored("p-one") == "B wrote this."
          assert rev(b) == b_rev

          # The same press, sent again once the history can be written.
          Repo.query!("DROP TRIGGER bp_test_fail_revision_trg ON revisions")
          assert %{saved: true} = save(a, "p-one", "A's.", b_rev, press)
          assert stored("p-one") == "A's."
          assert [_only] = history_with("B wrote this.")
        end
      end

      test "a third save in between is a new conflict, and leaves nothing in the history",
           %{a: a, b: b} do
        b_rev = conflict(a, b)
        assert %{saved: true, rev: c_rev} = save(b, "p-one", "C wrote this.", b_rev)

        reply = save(a, "p-one", "A's.", b_rev, %{"keep_mine" => true})
        assert %{saved: false, conflict: true, current_rev: ^c_rev} = reply
        assert stored("p-one") == "C wrote this."
        assert history_with("B wrote this.") == []

        assert %{saved: true} = save(a, "p-one", "A's.", c_rev, %{"keep_mine" => true})
        assert [_only] = history_with("C wrote this.")
      end

      # The table already says what A wrote, so nothing is saved, but A's next
      # save goes out on the answered revision without `keep_mine`.
      test "one that changes nothing keeps B's words before the save behind it",
           %{a: a, b: b} do
        b_rev = conflict(a, b)
        assert %{saved: true, rev: b_rev} = save_cell(b, "Same.", b_rev)

        assert %{saved: true, changed: false, rev: ^b_rev} =
                 save_cell(a, "Same.", b_rev, %{"keep_mine" => true})

        assert [_only] = history_with("B wrote this.")

        assert %{saved: true} = save(a, "p-one", "A's.", b_rev)
        assert stored("p-one") == "A's."
        assert [kept] = history_with("B wrote this.")
        assert text_of(kept.content["blocks"], "p-two") == "And B wrote that."
      end

      test "a second one on the same revision adds no second row", %{a: a, b: b} do
        b_rev = conflict(a, b)
        assert %{saved: true, rev: b_rev} = save_cell(b, "Same.", b_rev)
        keep = %{"keep_mine" => true}
        assert %{saved: true, rev: ^b_rev} = save_cell(a, "Same.", b_rev, keep)
        assert %{saved: true, rev: ^b_rev} = save_cell(a, "Same.", b_rev, keep)
        assert %{saved: true} = save(a, "p-one", "A's.", b_rev, keep)
        assert [_only] = history_with("B wrote this.")
      end

      test "one that changes nothing is not answered as saved when the history fails",
           %{a: a, b: b} do
        b_rev = conflict(a, b)
        assert %{saved: true, rev: b_rev} = save_cell(b, "Same.", b_rev)
        fail_history!("RAISE EXCEPTION 'bp_test: history is down'")

        reply = save_cell(a, "Same.", b_rev, %{"keep_mine" => true})
        assert %{saved: false, rejected: "history_not_saved", reason: @said} = reply
        assert stored("p-one") == "B wrote this."
      end

      test "an ordinary save that changes nothing adds no row", %{a: a, b: b} do
        b_rev = conflict(a, b)
        assert %{saved: true, rev: b_rev} = save_cell(b, "Same.", b_rev)
        assert %{saved: true, changed: false} = save_cell(a, "Same.", b_rev)
        assert history_with("B wrote this.") == []
      end

      test "without a revision it is refused", %{a: a, b: b} do
        conflict(a, b)
        assert %{saved: false} = save(a, "p-one", "A's.", nil, %{"keep_mine" => true})
        assert stored("p-one") == "B wrote this."
      end
    end
  end

  test "a form's Keep mine keeps B's words too", %{conn: conn} do
    {a, b} = {studio(conn), studio(conn)}
    b_rev = conflict(a, b)

    render_hook(a, "paper-block-autosave", %{
      "block_id" => "p-one",
      "text" => "A's.",
      "request_id" => Ecto.UUID.generate(),
      "if_rev" => b_rev,
      "keep_mine" => true
    })

    assert_reply(a, %{saved: true})
    refute stored("p-one") == "B wrote this."
    assert [_only] = history_with("B wrote this.")
  end

  # The insert replaces nothing itself, but moves A past B's revision, and what
  # A wrote behind it goes out without `keep_mine`.
  @tag :requires_plugins
  test "Keep mine on a master insert keeps B's words before the save behind it", %{conn: conn} do
    {a, b} = {studio(conn), studio(conn)}
    render_hook(a, "paper-save-master", %{"block_id" => "sec"})
    assert_reply(a, %{saved: true, master: %{id: master_id}})
    b_rev = conflict(a, b)

    render_hook(a, "paper-insert-master", %{
      "master_id" => master_id,
      "after_id" => "p-two",
      "request_id" => Ecto.UUID.generate(),
      "if_rev" => b_rev,
      "keep_mine" => true
    })

    assert_reply(a, %{saved: true, rev: rev})
    assert [_only] = history_with("B wrote this.")

    assert %{saved: true} = save(a, "p-one", "A's.", rev)
    assert stored("p-one") == "A's."
    assert [kept] = history_with("B wrote this.")
    assert kept.content["rev"] == b_rev
  end

  test "an ordinary save leaves the history as it was", %{conn: conn} do
    view = studio(conn)
    before = length(history())
    assert %{saved: true, rev: rev} = save(view, "p-one", "Mine.", rev(view))
    assert %{saved: true} = save(view, "p-one", "Mine again.", rev)
    assert stored("p-one") == "Mine again."
    assert length(history()) == before
  end
end
