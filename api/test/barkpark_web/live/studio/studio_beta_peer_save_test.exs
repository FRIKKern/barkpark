defmodule BarkparkWeb.Studio.StudioBetaPeerSaveTest do
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Content

  @dataset "production"
  @type_name "beta-peer-save"
  @doc_id "two-paragraphs"

  setup do
    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Beta peer saves",
          "fields" => [%{"name" => "body", "title" => "Body", "type" => "richText"}]
        },
        @dataset
      )

    {:ok, doc} =
      Content.create_document(
        @type_name,
        %{
          "doc_id" => @doc_id,
          "content" => %{
            "body" => %{"blocks" => [paragraph("p1", "One"), paragraph("p2", "Two")]}
          }
        },
        @dataset
      )

    %{rev: doc.rev}
  end

  test "after B saves, A sees B's block and can save another block twice", %{
    conn: conn,
    rev: base
  } do
    tab_a = open_beta(conn)
    tab_b = open_beta(conn)

    b_id = save(tab_b, base, "p2", "Two B")

    assert_reply(tab_b, %{
      saved: true,
      request_id: ^b_id,
      rev: b_rev,
      snapshot_order: [b_epoch, _]
    })

    [a_epoch, peer_order] = assert_block_echo(tab_a, "p2", "Two B", b_rev)
    refute a_epoch == b_epoch

    a_id = save(tab_a, b_rev, "p1", "One A")

    assert_reply(tab_a, %{
      saved: true,
      request_id: ^a_id,
      rev: a_rev,
      snapshot_order: [^a_epoch, save_order]
    })

    assert save_order > peer_order
    assert stored_text() == %{"p1" => "One A", "p2" => "Two B"}

    next_id = save(tab_a, a_rev, "p1", "One A again")
    assert_reply(tab_a, %{saved: true, request_id: ^next_id})
    assert stored_text() == %{"p1" => "One A again", "p2" => "Two B"}
  end

  test "a same-block edit on the old revision is refused and A can save after review", %{
    conn: conn,
    rev: base
  } do
    tab_a = open_beta(conn)
    tab_b = open_beta(conn)

    b_id = save(tab_b, base, "p2", "Two B")
    assert_reply(tab_b, %{saved: true, request_id: ^b_id, rev: b_rev})
    [epoch, peer_order] = assert_block_echo(tab_a, "p2", "Two B", b_rev)

    a_id = save(tab_a, base, "p2", "Two A from stale base")
    assert_reply(tab_a, %{saved: false, request_id: ^a_id, conflict: true, current_rev: ^b_rev})
    [^epoch, conflict_order] = assert_block_echo(tab_a, "p2", "Two B", b_rev)
    assert conflict_order > peer_order
    assert stored_text() == %{"p1" => "One", "p2" => "Two B"}

    next_id = save(tab_a, b_rev, "p2", "Two B then A")
    assert_reply(tab_a, %{saved: true, request_id: ^next_id})
    assert stored_text() == %{"p1" => "One", "p2" => "Two B then A"}
  end

  test "a retry from another session keeps the original snapshot order", %{conn: conn, rev: base} do
    tab_a = open_beta(conn)
    tab_b = open_beta(conn)

    first_id = save(tab_a, base, "p1", "One A")

    assert_reply(tab_a, %{
      saved: true,
      request_id: ^first_id,
      rev: first_rev,
      snapshot_order: [first_epoch, _] = first_order
    })

    later_id = save(tab_b, first_rev, "p2", "Two B")

    assert_reply(tab_b, %{
      saved: true,
      request_id: ^later_id,
      snapshot_order: [later_epoch, _]
    })

    refute first_epoch == later_epoch
    save(tab_b, base, "p1", "One A", first_id)

    assert_reply(tab_b, %{
      saved: true,
      request_id: ^first_id,
      replayed: true,
      rev: ^first_rev,
      snapshot_order: ^first_order
    })

    assert stored_text() == %{"p1" => "One A", "p2" => "Two B"}
  end

  defp open_beta(conn) do
    {:ok, view, _} = live(conn, scoped_studio("/d/#{@dataset}/studio/#{@type_name}/#{@doc_id}"))
    view |> element(~s([data-test-id="editor-mode-beta"])) |> render_click()
    assert has_element?(view, ~s([data-test-id="studio-doc-beta-shell"]))
    view
  end

  defp assert_block_echo(view, id, text, rev) do
    assert_push_event(view, "bp:block-update", %{
      block_id: ^id,
      block: %{"content" => [%{"value" => ^text}]},
      rev: ^rev,
      snapshot_order: [epoch, sequence] = order,
      request_id: nil
    })

    assert is_binary(epoch)
    assert is_integer(sequence)
    order
  end

  defp save(view, rev, id, text, request_id \\ Ecto.UUID.generate()) do
    render_hook(view, "paper-op", %{
      "request_id" => request_id,
      "if_rev" => rev,
      "op" => "patch-block",
      "id" => id,
      "patch" => Map.take(paragraph(id, text), ["content"])
    })

    request_id
  end

  defp paragraph(id, text) do
    %{"id" => id, "type" => "paragraph", "content" => [%{"type" => "text", "value" => text}]}
  end

  defp stored_text do
    {:ok, doc} = Content.get_document(Content.draft_id(@doc_id), @type_name, @dataset)

    for %{"id" => id, "content" => [%{"value" => text}]} <- doc.content["blocks"],
        into: %{},
        do: {id, text}
  end
end
