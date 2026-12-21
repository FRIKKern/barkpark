defmodule BarkparkWeb.Studio.LocalizedClearedStalePostTest do
  @moduledoc """
  #27691: B clears one language of a localizedText field while A edits
  another language of the same field. A's post left the page before B's
  clear reached it, so it still carries the cleared language as A's page
  drew it. The cleared language stays cleared: the post's untouched
  languages are what the page drew, not edits.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy

  @dataset "production"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "loc_cleared_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Localized cleared",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "caption",
              "title" => "Caption",
              "type" => "localizedText",
              "languages" => ["nob", "eng"]
            }
          ]
        },
        @dataset
      )

    id = "loc-cleared-#{n}"

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => id,
          "title" => "T0",
          "content" => %{"caption" => %{"nob" => "n0", "eng" => "e0"}}
        },
        @dataset
      )

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "loc-cleared-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "loc-cleared", @dataset, ~w(read write admin), ws_id)
    root = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio"

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
     type: type,
     id: id,
     path: "#{root}/_desk/#{type};#{id}"}
  end

  defp open(c) do
    {:ok, view, _html} = live(c.conn, c.path)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  # A post as the page sends it: every language under its dotted name,
  # `target` the one input that changed.
  defp posts(view, target, caption) do
    view
    |> element("#editor-form")
    |> render_change(%{
      "_target" => [target],
      "doc" => %{"title" => "T0"},
      "doc[caption].nob" => caption["nob"],
      "doc[caption].eng" => caption["eng"]
    })
  end

  defp stored(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, @dataset)
    doc.content
  end

  test "a language B cleared stays cleared after A's stale post of another language", c do
    a = open(c)
    b = open(c)

    posts(b, "doc[caption].nob", %{"nob" => "", "eng" => "e0"})
    assert eventually(fn -> stored(c)["caption"] == %{"eng" => "e0"} end)
    assert eventually(fn -> assigns(a).editor_form["caption"] == %{"eng" => "e0"} end)

    # A typed in English; the post left A's page before B's clear reached it.
    posts(a, "doc[caption].eng", %{"nob" => "n0", "eng" => "eA"})

    assert eventually(fn -> stored(c)["caption"]["eng"] == "eA" end)
    assert stored(c)["caption"] == %{"eng" => "eA"}
    assert assigns(a).editor_form["caption"] == %{"eng" => "eA"}
  end

  test "A's next post from its buffer keeps B's clear", c do
    a = open(c)
    b = open(c)

    posts(b, "doc[caption].nob", %{"nob" => "", "eng" => "e0"})
    assert eventually(fn -> assigns(a).editor_form["caption"] == %{"eng" => "e0"} end)

    posts(a, "doc[caption].eng", %{"nob" => "", "eng" => "eA"})

    assert eventually(fn -> stored(c)["caption"]["eng"] == "eA" end)
    assert stored(c)["caption"] == %{"eng" => "eA"}
  end

  test "A's own retype of the cleared language is still written", c do
    a = open(c)
    b = open(c)

    posts(b, "doc[caption].nob", %{"nob" => "", "eng" => "e0"})
    assert eventually(fn -> assigns(a).editor_form["caption"] == %{"eng" => "e0"} end)

    posts(a, "doc[caption].nob", %{"nob" => "nA", "eng" => "e0"})

    assert eventually(fn -> stored(c)["caption"]["nob"] == "nA" end)
    assert stored(c)["caption"] == %{"nob" => "nA", "eng" => "e0"}
  end

  test "A's stale clear of the other language leaves the field unset, not {}", c do
    a = open(c)
    b = open(c)

    posts(b, "doc[caption].nob", %{"nob" => "", "eng" => "e0"})
    assert eventually(fn -> assigns(a).editor_form["caption"] == %{"eng" => "e0"} end)

    # A emptied English; the post still carries B's cleared language as drawn.
    posts(a, "doc[caption].eng", %{"nob" => "n0", "eng" => ""})

    assert eventually(fn -> not Map.has_key?(stored(c), "caption") end)
  end

  test "B's clear of the only language stays cleared after A's stale post adds another", c do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => c.id, "title" => "T0", "content" => %{"caption" => %{"nob" => "n0"}}},
        @dataset
      )

    a = open(c)
    b = open(c)
    assert assigns(a).editor_form["caption"] == %{"nob" => "n0"}

    posts(b, "doc[caption].nob", %{"nob" => "", "eng" => ""})
    assert eventually(fn -> not Map.has_key?(stored(c), "caption") end)
    assert eventually(fn -> assigns(a).editor_form["caption"] in [nil, "", %{}] end)

    # A typed English; the post left A's page before B's clear reached it.
    posts(a, "doc[caption].eng", %{"nob" => "n0", "eng" => "eA"})

    assert eventually(fn -> get_in(stored(c), ["caption", "eng"]) == "eA" end)
    assert stored(c)["caption"] == %{"eng" => "eA"}
  end
end
