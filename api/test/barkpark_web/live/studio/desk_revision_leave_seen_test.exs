defmodule BarkparkWeb.Studio.DeskRevisionLeaveSeenTest do
  @moduledoc """
  #26994: A shows an old revision while B saves the title. B's save is told
  to A's page, but the revision's locked title does not show it, so the page
  keeps reporting the number of the value before B's save (bp-array-focus.js
  `recordSeen`). Leaving the revision draws the live form, B's words in it,
  and A's next edit must be merged from what that form shows, not from the
  number the revision form left: else the edit brings B's words back.

  `_bp_seen` is kept here as bp-array-focus.js keeps it (`onBorn`,
  `recordSeen`), from the events the server pushes.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy

  @dataset "production"
  @history ",changesInspectorTab=history,inspect=sanity%2Fstructure%2Fhistory"
  @title "doc[title]"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "rev_seen_#{n}"
    id = "rev-seen-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Seen",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    {:ok, _} = Content.create_document(type, %{"doc_id" => id, "title" => "Hello"}, @dataset)
    {:ok, _} = Content.publish_document(id, type, @dataset)
    [rev | _] = Content.list_revisions(id, type, @dataset, limit: 10)

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "rev-seen-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "rev-seen", @dataset, ~w(read write admin), ws_id)

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
     desk: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk/#{type};#{id}",
     type: type,
     id: id,
     rev: rev.id}
  end

  defp open(c) do
    {:ok, view, _} = live(c.conn, c.desk)
    render_async(view, 5_000)
    view
  end

  defp shown_title(view) do
    html = view |> element(~s(#editor-form input[name="doc[title]"])) |> render()
    [_, value] = Regex.run(~r/\svalue="([^"]*)"/, html)
    value
  end

  # bp-array-focus.js: each push the page took, applied to `seen` against what
  # the title input shows after the patch that carried it.
  defp take(view, seen) do
    shown = shown_title(view)

    receive do
      {ref, {:push_event, "bp:form-born", %{values: values, seqs: seqs}}}
      when ref == elem(view.proxy, 0) ->
        seen =
          case {values[@title], seqs[@title]} do
            {^shown, n} when is_integer(n) -> Map.put(seen, @title, n)
            {_, n} when is_integer(n) -> Map.put_new(seen, @title, 0)
            _ -> seen
          end

        take(view, Map.put(seen, "v", 2))

      {ref, {:push_event, "bp:form-remote-values", %{values: values} = payload}}
      when ref == elem(view.proxy, 0) ->
        seen =
          case {values[@title], payload[:seqs][@title]} do
            {%{value: ^shown}, [_was, new]} -> Map.put(seen, @title, new)
            {_, [was, _new]} -> Map.put_new(seen, @title, was)
            _ -> seen
          end

        take(view, Map.put(seen, "v", 2))
    after
      0 -> seen
    end
  end

  defp type_title(view, title, seen) do
    view
    |> element("#editor-form")
    |> render_change(%{
      "_target" => ["doc", "title"],
      "doc" => %{"title" => title},
      "_bp_seen" => Jason.encode!(seen)
    })
  end

  defp stored(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, @dataset)
    doc.title
  end

  test "after leaving an old revision, A editing B's word stores A's word", c do
    a = open(c)
    b = open(c)
    seen = take(a, %{})

    render_patch(a, c.desk <> @history <> ",rev=#{c.rev}")
    render_async(a, 5_000)
    assert shown_title(a) == "Hello"
    seen = take(a, seen)

    type_title(b, "Hello B", take(b, %{}))
    assert stored(c) == "Hello B"
    render(a)
    seen = take(a, seen)

    render_patch(a, c.desk)
    render_async(a, 5_000)
    assert shown_title(a) == "Hello B"
    seen = take(a, seen)

    type_title(a, "Hello A", seen)

    assert stored(c) == "Hello A"
  end
end
