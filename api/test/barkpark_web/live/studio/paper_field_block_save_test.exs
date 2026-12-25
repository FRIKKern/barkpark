defmodule BarkparkWeb.Studio.PaperFieldBlockSaveTest do
  use ExUnit.Case, async: true

  alias BarkparkWeb.Studio.PaperFieldBlock

  test "ordinary inner change carries the mounted revision without synthetic event params" do
    block = %{
      "id" => "c-price",
      "type" => "composite",
      "fields" => [%{"name" => "amount", "title" => "Amount", "type" => "string"}],
      "value" => %{"amount" => "299"}
    }

    assert {:ok, socket} =
             PaperFieldBlock.update(%{id: "paper-fb-c-price", block: block, if_rev: 7}, socket())

    assert {:noreply, _pending_socket} =
             PaperFieldBlock.handle_event("inner-change", %{"amount" => "399"}, socket)

    assert_receive {:paper_op,
                    %{
                      "op" => "patch-block",
                      "id" => "c-price",
                      "patch" => %{"value" => %{"amount" => "399"}},
                      "if_rev" => 7
                    }}
  end

  test "correlated form save preserves its draft until the parent echoes it" do
    block = %{
      "id" => "c-price",
      "type" => "composite",
      "label" => "Price",
      "fields" => [
        %{"name" => "amount", "title" => "Amount", "type" => "string"},
        %{"name" => "request_id", "title" => "Request ID", "type" => "string"}
      ],
      "value" => %{"amount" => "299", "request_id" => "old-field-value"}
    }

    assert {:ok, socket} =
             PaperFieldBlock.update(%{id: "paper-fb-c-price", block: block, if_rev: 7}, socket())

    assert {:noreply, pending_socket} =
             PaperFieldBlock.handle_event(
               "inner-flush",
               %{
                 "request_id" => "field-request-1",
                 "values" => %{"amount" => "399", "request_id" => "real-field-value"}
               },
               socket
             )

    assert_receive {:paper_op,
                    %{
                      "op" => "patch-block",
                      "id" => "c-price",
                      "patch" => %{
                        "value" => %{"amount" => "399", "request_id" => "real-field-value"}
                      },
                      "if_rev" => 7
                    }, "field-request-1"}

    # A refused write renders the old persisted block. The component retains
    # the draft so the browser can retry the complete value on the next View.
    assert {:ok, refused_socket} =
             PaperFieldBlock.update(%{id: "paper-fb-c-price", block: block}, pending_socket)

    assert refused_socket.assigns.value == %{
             "amount" => "399",
             "request_id" => "real-field-value"
           }

    assert refused_socket.assigns.pending_value?

    echoed_block =
      Map.put(block, "value", %{"amount" => "399", "request_id" => "real-field-value"})

    assert {:ok, confirmed_socket} =
             PaperFieldBlock.update(
               %{id: "paper-fb-c-price", block: echoed_block},
               refused_socket
             )

    assert confirmed_socket.assigns.value == %{
             "amount" => "399",
             "request_id" => "real-field-value"
           }

    refute confirmed_socket.assigns.pending_value?
  end

  test "correlated structural save carries the request id and retains the changed list" do
    block = %{
      "id" => "c-keywords",
      "type" => "arrayOf",
      "label" => "Keywords",
      "of" => %{"name" => "keyword", "type" => "string"},
      "value" => ["history"]
    }

    assert {:ok, socket} =
             PaperFieldBlock.update(
               %{id: "paper-fb-c-keywords", block: block, if_rev: 7},
               socket()
             )

    assert {:noreply, pending_socket} =
             PaperFieldBlock.handle_event(
               "inner-array-op",
               %{"action" => "add_row", "request_id" => "array-request-1"},
               socket
             )

    assert_receive {:paper_op,
                    %{
                      "op" => "patch-block",
                      "id" => "c-keywords",
                      "patch" => %{"value" => ["history", ""]},
                      "if_rev" => 7
                    }, "array-request-1"}

    assert {:ok, refused_socket} =
             PaperFieldBlock.update(%{id: "paper-fb-c-keywords", block: block}, pending_socket)

    assert refused_socket.assigns.value == ["history", ""]
    assert refused_socket.assigns.pending_value?
  end

  describe "a refused row action that is sent again" do
    test "Remove takes one row" do
      socket = open_rows(["A", "B", "C"])

      {refused, sent} = refused_op(socket, %{"action" => "remove_row", "index" => "0"})
      assert sent == ["B", "C"]

      {again, resent} = array_op(refused, %{"action" => "remove_row", "index" => "0"}, "press-1")
      assert resent == ["B", "C"]
      assert again.assigns.value == ["B", "C"]
    end

    test "Add adds one row" do
      socket = open_rows(["A"])

      {refused, sent} = refused_op(socket, %{"action" => "add_row"})
      assert sent == ["A", ""]

      {_again, resent} = array_op(refused, %{"action" => "add_row"}, "press-1")
      assert resent == ["A", ""]
    end

    test "Move does not move the row back" do
      socket = open_rows(["A", "B", "C"])

      {refused, sent} = refused_op(socket, %{"action" => "move_up", "index" => "1"})
      assert sent == ["B", "A", "C"]

      {_again, resent} = array_op(refused, %{"action" => "move_up", "index" => "1"}, "press-1")
      assert resent == ["B", "A", "C"]
    end

    test "Keep mine sends it under a new request id, and it is still one press" do
      press = %{"action" => "remove_row", "index" => "0", "op_id" => "the-press"}
      {refused, _sent} = refused_op(open_rows(["A", "B", "C"]), press)

      {_again, resent} = array_op(refused, press, "keep-mine-1")
      assert resent == ["B", "C"]
    end

    test "words typed after the refusal stay in their own row" do
      # `note` is stored in the row and not drawn, so the form does not send it.
      rows = for name <- ["A", "B", "C"], do: %{"name" => name, "note" => "note #{name}"}
      press = %{"action" => "remove_row", "index" => "0"}

      {refused, _sent} = refused_op(open_rows(rows, composite()), press)
      {again, _resent} = array_op(refused, press, "press-1")

      assert {:noreply, typed} =
               PaperFieldBlock.handle_event(
                 "inner-flush",
                 %{
                   "request_id" => "words-1",
                   "values" => %{"[0].name" => "B and more", "[1].name" => "C"}
                 },
                 again
               )

      assert typed.assigns.value == [
               %{"name" => "B and more", "note" => "note B"},
               %{"name" => "C", "note" => "note C"}
             ]
    end

    test "CONTROL: two presses are two actions, also after a refusal" do
      press = %{"action" => "remove_row", "index" => "0"}
      {refused, _sent} = refused_op(open_rows(["A", "B", "C"]), press)

      {_second, sent} = array_op(refused, press, "press-2")
      assert sent == ["C"]
    end

    test "CONTROL: two presses with no id are two actions" do
      press = %{"action" => "remove_row", "index" => "0"}
      socket = open_rows(["A", "B", "C"])

      assert {:noreply, socket} = PaperFieldBlock.handle_event("inner-array-op", press, socket)
      assert {:noreply, socket} = PaperFieldBlock.handle_event("inner-array-op", press, socket)
      assert socket.assigns.value == ["C"]
    end
  end

  defp composite do
    %{
      "name" => "person",
      "type" => "composite",
      "fields" => [%{"name" => "name", "title" => "Name", "type" => "string"}]
    }
  end

  defp rows_block(rows, element) do
    %{"id" => "c-rows", "type" => "arrayOf", "label" => "Rows", "of" => element, "value" => rows}
  end

  defp open_rows(rows, element \\ %{"name" => "row", "type" => "string"}) do
    block = rows_block(rows, element)

    assert {:ok, socket} =
             PaperFieldBlock.update(%{id: "paper-fb-c-rows", block: block, if_rev: 7}, socket())

    socket
  end

  # Sends the action and returns the list the paper was asked to store.
  defp array_op(socket, params, request_id) do
    params = Map.put(params, "request_id", request_id)
    assert {:noreply, socket} = PaperFieldBlock.handle_event("inner-array-op", params, socket)
    assert_receive {:paper_op, %{"patch" => %{"value" => sent}}, ^request_id}
    {socket, sent}
  end

  # The paper refuses it: the component is drawn again with the stored block.
  defp refused_op(socket, params) do
    stored = socket.assigns.block
    {pending, sent} = array_op(socket, params, "press-1")

    assert {:ok, refused} =
             PaperFieldBlock.update(%{id: "paper-fb-c-rows", block: stored}, pending)

    {refused, sent}
  end

  defp socket do
    %Phoenix.LiveView.Socket{assigns: %{__changed__: %{}}}
  end
end
