defmodule BarkparkWeb.Studio.PaperRowPressBrowserTest do
  @moduledoc """
  A row button in a paper's field block, in Chrome: another person has saved the
  same block, so the press is refused, and the person presses Keep mine. The
  press is made once: one row is gone, one is added, or one has moved. A word
  typed in between is stored, in the row it was typed in.

  Every case ends in the stored block. `paper_field_block_save_test.exs` has the
  component alone, and `__generic_field_flush.test.mjs` the hook alone.

  The page is held while the other person saves, so the press always leaves the
  browser with the old revision, as when the two happen at once.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, LabelFixtures, Tenancy}
  alias BarkparkWeb.PaperEditorTestHelpers
  alias Phoenix.LiveView.Debug

  @dataset "production"
  @block "c-rows"

  unless System.get_env("BP_STUDIO_BROWSER_TEST") == "1" do
    @moduletag skip: "Set BP_STUDIO_BROWSER_TEST=1 and install Playwright to run the browser test"
  end

  @moduletag timeout: 120_000, ownership_timeout: 120_000

  # `note` is stored in the row and not drawn, so the page never sends it: it
  # tells which row a word was stored in.
  defp row(name, note), do: %{"name" => name, "note" => "note #{note}"}

  defp before, do: [row("A", "A"), row("B", "B"), row("C", "C")]
  defp theirs, do: [row("A", "A"), row("B", "B"), row("C by another", "C")]

  setup do
    PaperEditorTestHelpers.pin_paper_canvas!("1")
    PaperEditorTestHelpers.seed_paper_schema!()
    slug = "row-press-#{System.unique_integer([:positive])}"

    block = %{
      "id" => @block,
      "type" => "arrayOf",
      "label" => "People",
      "ordered" => true,
      "of" => %{
        "name" => "person",
        "type" => "composite",
        "fields" => [%{"name" => "name", "title" => "Name", "type" => "string"}]
      },
      "value" => before()
    }

    {:ok, _} =
      Content.upsert_paper(
        LabelFixtures.paper_attrs(%{slug: slug, dataset: @dataset, blocks: [block]})
      )

    raw = "row-press-" <> Ecto.UUID.generate()
    workspace_id = Tenancy.get_default_workspace().id
    # A paper is edited in its published row, so its writer needs `publish`.
    rights = ~w(read write publish)
    {:ok, _} = Auth.create_token(raw, "row press", @dataset, rights, workspace_id)
    signed_in = post(scoped_conn(), "/login", %{"token" => raw})
    assert redirected_to(signed_in, 302)

    server = start_supervised!({Bandit, plug: @endpoint, ip: {127, 0, 0, 1}, port: 0})
    assert {:ok, {_, port}} = ThousandIsland.listener_info(server)

    browser =
      Port.open({:spawn_executable, System.find_executable("node")}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: [Path.expand("../../../support/paper_row_press_browser.mjs", __DIR__)]
      ])

    send_line(browser, %{
      origin: "http://localhost:#{port}",
      path: scoped_studio("/d/#{@dataset}/studio/paper/#{slug}"),
      block: @block,
      cookies: fetch_cookies(recycle_scoped(signed_in)).req_cookies
    })

    assert heard(browser, "") == "done"
    c = %{browser: browser, slug: slug}
    assert stored(c) == before()
    {:ok, c}
  end

  @tag :studio_browser
  test "Remove, refused, then Keep mine: one row is gone", c do
    refused(c, "remove_row", 0)
    keep_mine(c)
    assert_stored(c, [row("B", "B"), row("C by another", "C")])
  end

  @tag :studio_browser
  test "Add, refused, then Keep mine: one row is added", c do
    refused(c, "add_row", nil)
    keep_mine(c)
    assert_stored(c, theirs() ++ [:empty])
  end

  @tag :studio_browser
  test "Move, refused, then Keep mine: the row stands in its new place", c do
    refused(c, "move_up", 1)
    keep_mine(c)
    assert_stored(c, [row("B", "B"), row("A", "A"), row("C by another", "C")])
  end

  @tag :studio_browser
  test "a word typed after the refusal is stored, in its own row", c do
    refused(c, "remove_row", 0)
    say(c, %{do: "type", index: 0, text: " and more"})
    keep_mine(c)
    assert_stored(c, [row("B and more", "B"), row("C by another", "C")])
  end

  # ── the refusal ───────────────────────────────────────────────────────────

  # Another person saves the block while this page waits; then the button is
  # pressed. The page takes the two in that order, and the press names the
  # revision before the other save.
  defp refused(c, action, index) do
    view = view(c.slug)
    :ok = :sys.suspend(view)

    try do
      op = %{"op" => "patch-block", "id" => @block, "patch" => %{"value" => theirs()}}
      assert {:ok, _} = Content.apply_paper_block_op(c.slug, op, @dataset)

      assert wait(fn -> waiting?(view, &match?({:paper_block, _}, &1)) end),
             "the page was not told of the other save"

      say(c, %{do: "press", action: action, index: index})

      assert wait(fn ->
               waiting?(view, &match?(%{payload: %{"event" => "inner-array-op"}}, &1))
             end),
             "the press was not sent"
    after
      if Process.alive?(view), do: :sys.resume(view)
    end

    # Red if no refusal came, or if its Keep mine cannot be pressed.
    say(c, %{do: "refused"})
    assert stored(c) == theirs(), "the press was stored, not refused"
  end

  # The banner goes before the answer comes, so the answer is asked for: a press
  # that was refused again reads the same in the store as one never made.
  defp keep_mine(c) do
    refute saved?(c)
    say(c, %{do: "keep"})
    assert wait(fn -> saved?(c) end), "Keep mine was not saved: #{inspect(page(c))}"
  end

  defp saved?(c), do: match?(%{saved: true}, page(c)[:last_paper_save_result])

  defp page(c) do
    {:ok, %{assigns: assigns}} = Debug.socket(view(c.slug))
    Map.take(assigns, [:last_paper_save_result, :save_status, :paper_rev, :flash])
  end

  defp view(slug) do
    views =
      for %{pid: pid} <- Debug.list_liveviews(),
          {:ok, %{assigns: %{paper_doc: %{doc_id: ^slug}}}} <- [Debug.socket(pid)],
          do: pid

    assert [view] = views
    view
  end

  defp waiting?(view, message?) do
    {:messages, messages} = Process.info(view, :messages)
    Enum.any?(messages, message?)
  end

  # ── the store ─────────────────────────────────────────────────────────────

  defp stored(c) do
    block = c.slug |> Content.paper_blocks(@dataset) |> Enum.find(&(&1["id"] == @block))
    Enum.map(block["value"], &if(empty?(&1), do: :empty, else: &1))
  end

  defp empty?(%{} = row), do: Enum.all?(Map.values(row), &(&1 in [nil, ""]))
  defp empty?(value), do: value in [nil, ""]

  # Read once more after a while: nothing the page sends later changes it.
  defp assert_stored(c, want) do
    wait(fn -> stored(c) == want end)
    Process.sleep(700)
    assert stored(c) == want

    BarkparkWeb.QuietPages.wait()
    send_line(c.browser, %{do: "close"})
  end

  defp wait(done?, n \\ 50)
  defp wait(_done?, 0), do: false
  defp wait(done?, n), do: done?.() or (Process.sleep(100) && wait(done?, n - 1))

  # ── the browser ───────────────────────────────────────────────────────────

  defp send_line(browser, line), do: assert(Port.command(browser, Jason.encode!(line) <> "\n"))

  defp say(c, line) do
    send_line(c.browser, line)
    assert heard(c.browser, "") == "done"
  end

  defp heard(browser, output) do
    receive do
      {^browser, {:data, data}} ->
        output = output <> data
        if String.ends_with?(output, "\n"), do: String.trim(output), else: heard(browser, output)

      {^browser, {:exit_status, status}} ->
        flunk("The browser script ended (#{status}): #{output}")
    after
      45_000 -> flunk("The browser script went quiet: #{output}")
    end
  end
end
