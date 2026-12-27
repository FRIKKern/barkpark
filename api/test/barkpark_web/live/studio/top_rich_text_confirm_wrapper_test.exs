defmodule BarkparkWeb.Studio.TopRichTextConfirmWrapperTest do
  @moduledoc """
  The digest of a top-level rich text drawn anew (`bp:form-confirmed`) names the
  wrapper its text is drawn in (`wraps`), so the page takes the digest only once
  that text stands on it: LiveView keeps a patch of the form back while a post is
  on its way, but not the events beside it. A name that is not the drawn
  wrapper's would leave the digest waiting for good.

  What the page does with it: `paper-editor-host-tests/__form_confirmed_ok.test.mjs`.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText

  @moduletag :studio_live

  setup %{conn: conn}, do: setup_doc(conn)

  defp open_tab(c, surface) do
    path =
      case surface do
        :desk -> "#{c.root}/_desk/#{c.type};#{c.id}"
        :studio -> "#{c.root}/#{c.type}/#{c.id}"
      end

    {:ok, view, _html} = live(c.conn, path)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  # The body's wrapper id, as the page has it.
  defp body_wrap(view) do
    [id] = Regex.run(~r/id="(bp-rt-wrap-body-[^"]+)"/, render(view), capture: :all_but_first)
    id
  end

  # Each push of the body's digest since the last call, oldest first.
  defp pushes(%{proxy: {ref, _topic, _}} = view) do
    render(view)

    fn ->
      receive do
        {^ref, {:push_event, "bp:form-confirmed", detail}} -> detail
      after
        300 -> :none
      end
    end
    |> Stream.repeatedly()
    |> Enum.take_while(&(&1 != :none))
    |> Enum.filter(&is_map_key(&1.oks, "doc[body]"))
  end

  defp gen(view), do: :sys.get_state(view.pid).socket.assigns[:editor_form_gen] || 0

  for surface <- [:desk, :studio] do
    @surface surface

    test "#{surface}: the digest of a drawn body names the wrapper the body is drawn in", c do
      a = open_tab(c, @surface)
      b = open_tab(c, @surface)

      # The load.
      assert [loaded] = pushes(a)
      assert loaded[:wraps] == %{"doc[body]" => body_wrap(a)}
      pushes(b)

      # B's save, drawn on A's page in a new wrapper.
      was = body_wrap(a)
      send_post(b, "doc[body]", %{"doc" => %{"title" => "T0", "body" => "<p>body0 B</p>"}})
      assert eventually(fn -> words(stored(c)["body"]) == ["body0 B"] end)
      assert eventually(fn -> gen(a) == 1 end)

      drawn = List.last(pushes(a))
      assert body_wrap(a) != was, "the body was not drawn anew: no test"
      assert drawn[:wraps] == %{"doc[body]" => body_wrap(a)}

      # B's own post, confirmed: B's page shows that text already.
      assert Enum.any?(pushes(b), &(not is_map_key(&1, :wraps)))
    end
  end
end
