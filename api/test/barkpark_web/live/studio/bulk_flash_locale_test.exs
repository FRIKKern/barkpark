defmodule BarkparkWeb.Studio.BulkFlashLocaleTest do
  @moduledoc """
  task-94302ea02230b040: in an nb-NO workspace the Studio list's bulk publish
  flash was English ("Published 1 of 3. 1 blocked by the publish wall — …
  (1 failed)"), apart from the slug-owner note task-dde11dc316d0267b
  translated. `Shared.BulkTally` now says every sentence of its own in the
  page's locale. The wall's detail (field, rule, fix) is the label spine's
  server text, as in the desk's summary, and stays as it is.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Content, LabelFixtures, Tenancy, TenancyFixtures}
  alias BarkparkWeb.Studio.StudioLive.Shared.BulkTally

  # The flash's own words in English; none may show under nb_NO.
  @english [
    "Published",
    "Unpublished",
    " of ",
    "blocked by the publish wall",
    "failed",
    "cancelled by plugin rules",
    "had no draft changes",
    "not published",
    "skipped",
    "still referenced"
  ]

  setup %{conn: conn} do
    prev = System.get_env("BARKPARK_PAPER_CANVAS")
    System.put_env("BARKPARK_PAPER_CANVAS", "1")

    on_exit(fn ->
      if prev,
        do: System.put_env("BARKPARK_PAPER_CANVAS", prev),
        else: System.delete_env("BARKPARK_PAPER_CANVAS")
    end)

    {ws, p} = TenancyFixtures.ensure_default_scope!()
    {:ok, ws} = Tenancy.set_workspace_locale(ws, "nb-NO")
    ds = Content.paper_default_dataset()

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "paper",
          "title" => "Papers",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "keywords",
              "title" => "Keywords",
              "type" => "arrayOf",
              "of" => %{"type" => "string"}
            }
          ]
        },
        ds,
        workspace_id: ws.id,
        project_id: p.id
      )

    LabelFixtures.register_tags!(ds)
    n = System.unique_integer([:positive])

    raw = "bfl-token-" <> Ecto.UUID.generate()
    {:ok, _} = Barkpark.Auth.create_token(raw, "bfl", ds, ~w(read write admin), ws.id)

    %{
      conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
      ws: ws,
      p: p,
      ds: ds,
      n: n
    }
  end

  defp draft!(c, id, extra) do
    labels =
      if extra[:labels] == false,
        do: %{},
        else: LabelFixtures.with_registered_labels(%{}, c.ds, 3)

    {:ok, _} =
      Content.create_document(
        "paper",
        %{"_id" => id, "title" => id, "blocks" => blocks(id)}
        |> Map.merge(labels)
        |> Map.merge(Map.drop(extra, [:labels])),
        c.ds,
        workspace_id: c.ws.id,
        project_id: c.p.id
      )

    id
  end

  defp blocks(text) do
    [
      %{"id" => "h-1", "type" => "heading", "text" => "Title"},
      %{"id" => "b-1", "type" => "paragraph", "content" => [%{"type" => "text", "value" => text}]}
    ]
  end

  defp info_flash(html) do
    html |> LazyHTML.from_document() |> LazyHTML.query(".flash-info") |> LazyHTML.text()
  end

  test "a bulk publish with one published, one walled and one failed says it in Norwegian", c do
    ok = draft!(c, "bfl-ok-#{c.n}", %{})
    walled = draft!(c, "bfl-walled-#{c.n}", %{labels: false})
    failed = draft!(c, "bfl-failed-#{c.n}", %{"keywords" => ["k1", nil]})

    {:ok, view, _html} =
      live(c.conn, "/w/#{c.ws.slug}/p/#{c.p.slug}/d/#{c.ds}/studio/paper")

    for id <- [ok, walled, failed], do: render_click(view, "toggle-doc-checkbox", %{"id" => id})
    flash = view |> render_click("bulk-publish", %{}) |> info_flash()

    assert flash =~ "Publiserte 1 av 3. 1 stoppet av publiseringsveggen — "
    assert flash =~ ~r/ \(1 mislyktes\)$/

    # The wall's detail is the label spine's own text; the rest is ours.
    [_, detail] = Regex.run(~r/publiseringsveggen — (.*) \(1 mislyktes\)$/, flash)
    ours = String.replace(flash, detail, "")

    for word <- @english,
        do: refute(ours =~ word, "English #{inspect(word)} in #{inspect(flash)}")
  end

  test "the plugin, unpublish and skip notes say it in Norwegian" do
    Gettext.with_locale(BarkparkWeb.Gettext, "nb_NO", fn ->
      t = %BulkTally{ok: 1, halted: 2, err: 1}

      said = [
        BulkTally.flash(t, :publish, 4),
        BulkTally.flash(%{t | err: 0}, :unpublish, 3),
        BulkTally.flash(%BulkTally{ok: 2}, :unpublish, 2),
        BulkTally.flash(%BulkTally{ok: 1, err: 2}, :publish, 3),
        BulkTally.skip_note(:publish, 2, 0),
        BulkTally.skip_note(:unpublish, 1, 1),
        BulkTally.skip_note(:unpublish, 2, 3)
      ]

      assert said == [
               "Publiserte 1 av 4. 2 avbrutt av utvidelsesregler (1 mislyktes).",
               "Avpubliserte 1 av 3. 2 avbrutt av utvidelsesregler.",
               "Avpubliserte 2 av 2",
               "Publiserte 1 av 3 (2 mislyktes)",
               " 2 hadde ingen utkastendringer å publisere.",
               " 1 var ikke publisert. 1 hoppet over: andre dokumenter viser fortsatt til det. " <>
                 "Åpne det for å se gjennom referansene før du avpubliserer.",
               " 2 var ikke publisert. 3 hoppet over: andre dokumenter viser fortsatt til dem. " <>
                 "Åpne hvert av dem for å se gjennom referansene før du avpubliserer."
             ]
    end)
  end

  test "under en the flash keeps its English words" do
    Gettext.with_locale(BarkparkWeb.Gettext, "en", fn ->
      assert BulkTally.flash(%BulkTally{ok: 1, halted: 2, err: 1}, :publish, 4) ==
               "Published 1 of 4. 2 cancelled by plugin rules (1 failed)."

      assert BulkTally.skip_note(:unpublish, 1, 2) ==
               " 1 was not published. 2 skipped: still referenced by other documents — " <>
                 "open each to review the references before unpublishing."
    end)
  end
end
