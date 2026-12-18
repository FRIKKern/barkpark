defmodule BarkparkWeb.Studio.WallTextLocaleTest do
  @moduledoc """
  task-235ae87650420855: in an nb-NO workspace the publish wall's detail was
  the label spine's English (field, rule, fix) inside an otherwise Norwegian
  Studio flash or desk summary. The Studio now says it in the page's locale
  (`Shared.WallText`). The API keeps `LabelSpine`'s English.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Content
  alias Barkpark.Content.LabelSpine
  alias Barkpark.{LabelFixtures, Tenancy, TenancyFixtures}
  alias BarkparkWeb.Studio.StudioLive.Shared

  @desc "A description that is long enough to pass the spine."
  @why "a rationale that is long enough to count"

  defp entry(tag, strength), do: %{"tag" => tag, "strength" => strength, "rationale" => @why}

  # One refusal per `fail(` call site in `LabelSpine`.
  defp refusals do
    [
      LabelSpine.validate("not a map"),
      LabelSpine.validate(%{"description" => @desc, "tags" => "scalar"}),
      LabelSpine.validate_shape(%{"tags" => "scalar"}),
      LabelSpine.validate(%{"description" => "short"}),
      LabelSpine.validate(%{}),
      LabelSpine.validate(%{"description" => @desc}),
      LabelSpine.validate(%{"description" => @desc, "tags" => []}),
      LabelSpine.validate(%{
        "description" => @desc,
        "tags" => for(i <- 1..13, do: entry("t#{i}", i))
      }),
      LabelSpine.validate(%{"description" => @desc, "tags" => ["x"]}),
      LabelSpine.validate(%{"description" => @desc, "tags" => [entry("Bad Tag", 50)]}),
      LabelSpine.validate(%{
        "description" => @desc,
        "tags" => [%{"strength" => 50, "rationale" => @why}]
      }),
      LabelSpine.validate(%{"description" => @desc, "tags" => [entry("a", 200)]}),
      LabelSpine.validate(%{"description" => @desc, "tags" => [entry("a", "high")]}),
      LabelSpine.validate(%{
        "description" => @desc,
        "tags" => [%{"tag" => "a", "strength" => 5, "rationale" => "short"}]
      }),
      LabelSpine.validate(%{
        "description" => @desc,
        "tags" => [%{"tag" => "a", "strength" => 5}]
      }),
      LabelSpine.validate(%{"description" => @desc, "tags" => [entry("a", 5), entry("b", 5)]}),
      LabelSpine.validate(%{"description" => @desc, "tags" => [entry("a", 5), entry("a", 6)]})
    ]
    |> Enum.map(fn {:error, {:label_spine, details}} -> details end)
  end

  defp nb(fun), do: Gettext.with_locale(BarkparkWeb.Gettext, "nb_NO", fun)
  defp en(fun), do: Gettext.with_locale(BarkparkWeb.Gettext, "en", fun)

  test "every label-spine refusal has its own Norwegian rule and fix" do
    details = refusals()

    # A new `fail(` site in LabelSpine needs its text in Shared.WallText and a
    # row here (2 of the 19 are the `fail/3` and `fail/4` definitions).
    sites = Regex.scan(~r/\bfail\(/, File.read!("lib/barkpark/content/label_spine.ex"))
    assert length(sites) - 2 == length(details)

    for d <- details do
      said = nb(fn -> Shared.format_wall_details(d) end)

      assert String.starts_with?(said, d.field <> " — "), said
      refute said =~ d.rule, "English rule in #{inspect(said)}"
      refute said =~ d.fix, "English fix in #{inspect(said)}"
    end
  end

  test "the Norwegian keeps the numbers, the entry and the tag the spine named" do
    [_, _, _, short | _] = details = refusals()

    assert nb(fn -> Shared.format_wall_details(short) end) ==
             "description — En beskrivelse må ha innhold (minst 20 tegn). — Skriv en " <>
               "beskrivelse som oppsummerer dokumentet i en setning eller to."

    bad = Enum.at(details, 9)

    assert nb(fn -> Shared.format_wall_details(bad) end) ==
             "tag — En tagg må samsvare med ^[a-z0-9-]+$ (små bokstaver, sifre og " <>
               "bindestreker). — Skriv om tagg #0 \"Bad Tag\" med bare a-z, 0-9 og bindestreker."

    many = Enum.at(details, 7)
    assert nb(fn -> Shared.format_wall_details(many) end) =~ "høyst 12 tagger (fikk 13)"
  end

  test "under en the detail is the label spine's own words" do
    for d <- refusals() do
      assert en(fn -> Shared.format_wall_details(d) end) ==
               Enum.join([d.field, d.rule, d.fix], " — ")
    end
  end

  test "a reworded rule or fix falls back to the spine's English" do
    [_, _, _, short | _] = refusals()

    for d <- [
          %{short | rule: "A description must say something (at least 20 characters)."},
          %{short | fix: "Write a better description."},
          %{short | rule: "A description must be non-trivial (at least 20 characters)!"},
          %{field: "tags", rule: "A brand-new rule.", fix: "A brand-new fix for entry #2."}
        ] do
      assert nb(fn -> Shared.format_wall_details(d) end) ==
               Enum.join([d.field, d.rule, d.fix], " — ")
    end

    # A known rule whose fix lost the entry the Norwegian needs.
    [_, _, _, _, _, _, _, _, not_object | _] = refusals()
    lost = %{not_object | fix: "Replace that entry with an object."}

    assert nb(fn -> Shared.format_wall_details(lost) end) ==
             Enum.join([lost.field, lost.rule, lost.fix], " — ")
  end

  test "the unknown-tag and duplicate frames say it in Norwegian" do
    nb(fn ->
      assert Shared.format_wall_details(%{
               unknown: ["serach", "zzz"],
               suggestions: %{"serach" => ["search", "seat"]}
             }) == "ukjent tagg 'serach' — mente du 'search', 'seat'? · ukjent tagg 'zzz'"

      assert Shared.format_wall_details(%{duplicate_of: "paper-live"}) ==
               "duplikat av paper-live — utvid det dokumentet, eller oppgi " <>
                 "content.supersedes: \"paper-live\" hvis dette dokumentet erstatter det"
    end)
  end

  describe "the desk" do
    setup %{conn: conn} do
      {ws, p} = TenancyFixtures.ensure_default_scope!()
      {:ok, ws} = Tenancy.set_workspace_locale(ws, "nb-NO")
      ds = Content.paper_default_dataset()

      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => "paper",
            "title" => "Papers",
            "visibility" => "public",
            "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
          },
          ds,
          workspace_id: ws.id,
          project_id: p.id
        )

      LabelFixtures.register_tags!(ds)
      raw = "wtl-token-" <> Ecto.UUID.generate()
      {:ok, _} = Barkpark.Auth.create_token(raw, "wtl", ds, ~w(read write admin), ws.id)
      id = "wtl-bare-#{System.unique_integer([:positive])}"

      blocks = [
        %{"id" => "h-1", "type" => "heading", "text" => "Title"},
        %{"id" => "b-1", "type" => "paragraph", "content" => [%{"type" => "text", "value" => id}]}
      ]

      # No description and no tags: the spine refuses it.
      {:ok, _} =
        Content.create_document("paper", %{"_id" => id, "title" => id, "blocks" => blocks}, ds,
          workspace_id: ws.id,
          project_id: p.id
        )

      %{
        conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
        path: "/w/#{ws.slug}/p/#{p.slug}/d/#{ds}/studio/_desk/paper",
        id: id
      }
    end

    test "a bulk publish the wall refuses gives its reason in Norwegian", c do
      prev = System.get_env("BARKPARK_PAPER_CANVAS")
      System.put_env("BARKPARK_PAPER_CANVAS", "1")

      on_exit(fn ->
        if prev,
          do: System.put_env("BARKPARK_PAPER_CANVAS", prev),
          else: System.delete_env("BARKPARK_PAPER_CANVAS")
      end)

      {:ok, view, _html} = live(c.conn, c.path)
      render_async(view, 5_000)
      [_, pane] = Regex.run(~r/<section[^>]* id="(desk-pane-1-[^"]+)"/, render(view))
      render_click(view, "bulk-select", %{"pane" => pane, "on" => "true"})

      view
      |> element(~s([data-pane-index="1"] .bulk-check input[phx-value-id="#{c.id}"]))
      |> render_click(%{"id" => c.id})

      render_click(view, "bulk-publish", %{"pane" => pane})
      BarkparkWeb.PublishReviewTestHelpers.confirm(view)

      assert_push_event(view, "desk:bulk-toast", %{title: title, description: said}, 5_000)
      assert title == "Publiserte 0 av 1"

      assert said ==
               "1 stoppet av publiseringsveggen — description — Et publisert dokument må ha " <>
                 "en beskrivelse. — Legg til en `description`-tekst på minst 20 tegn."
    end
  end
end
