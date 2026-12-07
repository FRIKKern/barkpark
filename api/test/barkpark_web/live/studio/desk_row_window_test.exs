defmodule BarkparkWeb.Studio.DeskRowWindowTest do
  @moduledoc """
  A desk list longer than 150 rows draws only the rows near the view
  (`Desk.RowWindow`), as the TanStack Studio's `RowWindow` does: a window
  between two spacers that keep the scroll height. The browser says which
  rows are in view (`rows-window`); the server draws them and 60 past each
  edge. big-list.spec.ts:128 scrolls to row 400 and expects row 1 gone.
  """
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Content.Document
  alias Barkpark.Repo
  alias Barkpark.Tenancy
  alias BarkparkWeb.Studio.Desk.RowWindow

  @dataset "production"
  @type_name "drw_item"
  @count 300
  @pane ~s([data-pane-index="1"])
  @list ~s([data-pane-index="1"] [role="list"])
  @bar ~s([data-pane-index="1"] [role="region"][aria-label="Bulk actions"])

  setup %{conn: conn} do
    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Window items",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    now = DateTime.utc_now() |> DateTime.truncate(:microsecond)

    # Newest first: row k (1-based) is item 301 - k.
    rows =
      for i <- 1..@count do
        at = DateTime.add(now, i - @count, :second)
        num = String.pad_leading("#{i}", 4, "0")

        %{
          doc_id: "drw-#{num}",
          type: @type_name,
          dataset: @dataset,
          workspace_id: ws.id,
          project_id: proj.id,
          title: "Window item #{num}",
          status: "published",
          content: %{"title" => "Window item #{num}"},
          rev: "rev-drw-#{num}",
          inserted_at: at,
          updated_at: at
        }
      end

    Repo.insert_all(Document, rows)

    raw = "drw-token-" <> Ecto.UUID.generate()

    {:ok, _} =
      Auth.create_token(
        raw,
        "drw",
        @dataset,
        ["read", "write", "admin"],
        Tenancy.get_default_workspace().id
      )

    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})
    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"
    {:ok, view, _html} = live(conn, "#{base}/#{@type_name}")
    render_async(view, 5_000)

    {:ok, view: view, ws: ws, proj: proj}
  end

  # The rows drawn, by their place in the list (1-based).
  defp drawn(view) do
    view
    |> element(@list)
    |> render()
    |> then(&Regex.scan(~r/aria-posinset="(\d+)"/, &1))
    |> Enum.map(fn [_, pos] -> String.to_integer(pos) end)
  end

  defp grown(view, want \\ @count, tries \\ 200) do
    render_async(view, 5_000)

    cond do
      render(view) =~ ~s(data-row-window="#{want}") -> view
      tries == 0 -> flunk("the list never held #{want} rows")
      true -> Process.sleep(20) && grown(view, want, tries - 1)
    end
  end

  defp scroll_to_bottom(view),
    do: view |> element(@list <> ~s([phx-viewport-bottom="more"])) |> render_hook("more", %{})

  defp in_view(view, params),
    do: view |> element(@list) |> render_hook("rows-window", params)

  defp spacer(view, side) do
    [_, px] = Regex.run(~r/data-rw-#{side}[^>]*style="height: ([\d.]+)px"/, render(view))
    String.to_float(px)
  end

  test "a list grown past 150 rows draws the rows about its old end, between spacers", %{
    view: view
  } do
    # A first page draws all its rows, with no window.
    assert drawn(view) == Enum.to_list(1..100)
    refute render(view) =~ "data-row-window"

    view |> tap(&scroll_to_bottom/1) |> grown()

    # The view was at row 100 (scrolled, or walked there with the keys): the
    # rows drawn stay, and 60 more come below, so the patch only adds rows
    # and the one with focus keeps it. From the first row: no spacer before.
    assert drawn(view) == Enum.to_list(1..160)
    html = view |> element(@list) |> render()
    assert length(Regex.scan(~r/role="listitem"/, html)) == 160
    assert length(Regex.scan(~r/aria-setsize="300"/, html)) == 160
    refute html =~ "data-rw-before"
    assert spacer(view, "after") == 140 * 49.0
    # Its scroller does not anchor on a spacer (`overflow-anchor: none`).
    assert has_element?(view, ~s(#{@pane} .list-rows[data-windowed]))
    # The spacer after the rows is the list's last child: LiveView's scroll
    # hook reads its bottom as the list's end.
    assert html =~ ~r/data-rw-after[^>]*><\/div>\s*<\/div>\s*\z/
  end

  test "the rows in view and 60 past each edge are drawn; a row's id names its document", %{
    view: view
  } do
    view |> tap(&scroll_to_bottom/1) |> grown()

    in_view(view, %{"first" => 200, "last" => 215, "pitch" => 52.5})

    # Rows 201 to 216 are in view (0-based 200..215): 141 to 276 are drawn.
    assert drawn(view) == Enum.to_list(141..276)
    # The rows above are a spacer now, the first child.
    assert view |> element(@list) |> render() =~ ~r/^<div[^>]*>\s*<div data-rw-before/
    refute has_element?(view, @list <> ~s( [aria-posinset="1"]))

    assert has_element?(
             view,
             ~s(#{@pane} [id$="-item-drw-0160"][aria-posinset="141"]),
             "Window item 0160"
           )

    assert spacer(view, "before") == 140 * 52.5
    assert spacer(view, "after") == 24 * 52.5

    # A row's link has an id of its row's: LiveView keys a node without one
    # by its place in the loop, and a move would hand it to another row.
    row = view |> element(@list <> ~s( [aria-posinset="141"])) |> render()
    [_, id] = Regex.run(~r/^<div[^>]*\bid="([^"]+)"/, row)
    assert row =~ ~r/<a [^>]*\bid="#{Regex.escape(id)}-open"/

    # The end of the list: the window stops at its last row, and still
    # holds 120 rows.
    in_view(view, %{"first" => 285, "last" => 299, "pitch" => 52.5})
    assert drawn(view) == Enum.to_list(181..300)
    assert spacer(view, "after") == 0.0
    assert has_element?(view, @list <> ~s( [aria-posinset="300"]), "Window item 0001")
  end

  test "a payload that is not rows in view changes nothing", %{view: view} do
    view |> tap(&scroll_to_bottom/1) |> grown()

    for bad <- [
          %{"first" => "200", "last" => 215},
          %{"first" => -1, "last" => 10},
          %{"first" => 20, "last" => 10},
          %{"last" => 10},
          %{}
        ] do
      in_view(view, bad)
      assert drawn(view) == Enum.to_list(1..160)
    end

    # A pitch out of reason keeps the one before.
    in_view(view, %{"first" => 100, "last" => 110, "pitch" => 9_999})
    assert spacer(view, "before") == 40 * 49.0
  end

  test "a view asking for more than 300 rows is cut at its top" do
    socket = %Phoenix.LiveView.Socket{assigns: %{__changed__: %{}}}
    moved = RowWindow.move(socket, %{"first" => 0, "last" => 1_000})
    assert moved.assigns.row_window == {640, 1_061}

    # A whole list of 300 in view is drawn whole.
    moved = RowWindow.move(socket, %{"first" => 0, "last" => 299})

    assert RowWindow.drawn(%{pane: %{kind: :list}, data: list(300)} |> Map.merge(moved.assigns)).first ==
             0

    # A list of 150 rows draws every row: no window.
    assert RowWindow.drawn(%{pane: %{kind: :list}, data: list(150)}) == nil
    assert RowWindow.drawn(%{pane: %{kind: :list}, data: list(151)}).stop == 120
  end

  defp list(n), do: %{ok?: true, result: %{entries: List.duplicate(%{}, n)}}

  # task-e7623dd22ff3f5a6: the rows are keyed (`ListRow`), so a window that
  # moves 40 rows sends the rows new to it. Tracked by their place in the
  # loop, every row drawn was sent again: about 135 rows, 85 KB, a frame
  # dropped on a scroll (big-list.spec.ts's F11 frame time).
  test "a window's move sends only the rows new to it", %{view: view} do
    view |> tap(&scroll_to_bottom/1) |> grown()
    in_view(view, %{"first" => 200, "last" => 215})
    assert drawn(view) == Enum.to_list(141..276)

    sent = sent_by(view, fn -> in_view(view, %{"first" => 240, "last" => 255}) end)

    assert drawn(view) == Enum.to_list(181..300)
    # Rows 277 to 300 are new: items 0024 to 0001.
    titles = Regex.scan(~r/Window item (\d{4})/, sent, capture: :all_but_first) |> List.flatten()

    assert titles |> Enum.uniq() |> Enum.sort() ==
             Enum.map(1..24, &String.pad_leading("#{&1}", 4, "0"))
  end

  # Everything the LiveView process sends to the page while `fun` runs (its
  # diffs), as one string (as desk_held_title_row_test.exs).
  defp sent_by(view, fun) do
    :erlang.trace(view.pid, true, [:send])
    fun.()
    :erlang.trace(view.pid, false, [:send])

    Stream.repeatedly(fn ->
      receive do
        {:trace, _pid, :send, msg, _to} ->
          inspect(msg, limit: :infinity, printable_limit: :infinity)
      after
        0 -> nil
      end
    end)
    |> Enum.take_while(& &1)
    |> Enum.join("\n")
  end

  test "a Shift-click ticks every row between, drawn or not", %{view: view} do
    view |> tap(&scroll_to_bottom/1) |> grown()

    render_click(view, "bulk-select", %{"pane" => pane_id(view), "on" => "true"})
    in_view(view, %{"first" => 0, "last" => 15})
    # The tick too.
    assert has_element?(view, @list <> ~s( [aria-posinset="1"] .bulk-check input[id$="-tick"]))
    tick(view, "drw-0300")
    assert has_element?(view, ~s(#{@bar} [role="status"]), "1 selected")

    in_view(view, %{"first" => 200, "last" => 215})
    refute has_element?(view, @list <> ~s( [aria-posinset="1"]))
    # Row 211 is item 0090.
    tick(view, "drw-0090", true)
    assert has_element?(view, ~s(#{@bar} [role="status"]), "211 selected")

    # Back at the top, the first row is drawn ticked.
    in_view(view, %{"first" => 0, "last" => 15})

    assert has_element?(
             view,
             ~s(#{@list} .bulk-row[data-picked] input[phx-value-id="drw-0300"][checked])
           )
  end

  test "a live insert keeps the window where it was; a shorter list pulls it back", c do
    %{view: view} = c
    view |> tap(&scroll_to_bottom/1) |> grown()
    in_view(view, %{"first" => 200, "last" => 215})
    assert drawn(view) == Enum.to_list(141..276)

    # Someone saves a new document: it reads in at the top, and the rows in
    # view stay drawn where they were.
    # The list holds the 300 rows it had read, now from the new one down.
    insert(c, "drw-new", "Window item new")
    changed(view, "drw-new")

    eventually(fn ->
      has_element?(view, @list <> ~s( [aria-posinset="141"]), "Window item 0161")
    end)

    assert drawn(view) == Enum.to_list(141..276)
    assert has_element?(view, @list <> ~s( [aria-setsize="300"]))

    # Most of the list goes: a window past the new end moves back inside it.
    Repo.delete_all(from d in Document, where: d.type == @type_name and d.doc_id < "drw-0120")
    changed(view, "drw-0001")
    grown(view, 182)
    assert drawn(view) == Enum.to_list(63..182)
    assert spacer(view, "after") == 0.0
  end

  defp eventually(fun),
    do: assert(Enum.any?(1..250, fn _ -> fun.() or (Process.sleep(20) && false) end))

  defp changed(view, id),
    do: send(view.pid, {:document_changed, %{type: @type_name, doc_id: id}})

  defp insert(c, id, title) do
    now = DateTime.utc_now() |> DateTime.truncate(:microsecond) |> DateTime.add(5, :second)

    Repo.insert_all(Document, [
      %{
        doc_id: id,
        type: @type_name,
        dataset: @dataset,
        workspace_id: c.ws.id,
        project_id: c.proj.id,
        title: title,
        status: "published",
        content: %{"title" => title},
        rev: "rev-" <> id,
        inserted_at: now,
        updated_at: now
      }
    ])
  end

  defp pane_id(view) do
    [_, id] = Regex.run(~r/<section[^>]* id="(desk-pane-1-[^"]+)"/, render(view))
    id
  end

  defp tick(view, id, range \\ false) do
    params = if range, do: %{"id" => id, "range" => "true"}, else: %{"id" => id}
    view |> element(~s(#{@list} .bulk-check input[phx-value-id="#{id}"])) |> render_click(params)
  end
end
