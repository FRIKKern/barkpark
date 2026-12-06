defmodule BarkparkWeb.Studio.DeskPublishedPaperStoredRowTest do
  @moduledoc """
  The desk's published paper is drawn from the stored row, never from a
  viewer's redacted read (task-3bab191d692cff29). `reader_html/3` can write
  a stale cache back to the row (task-4b46da22ae81bc7e); fed the redacted
  doc, it stored the row without its private field. Found by rev-rs2 on
  #35912 at be00b5bee1.
  """
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest

  alias Barkpark.Accounts
  alias Barkpark.Content
  alias Barkpark.Content.Document
  alias Barkpark.Repo
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias Barkpark.Tenancy.{Role, RolePermission}

  @dataset "production"
  @published "?perspective=published"
  @secret "desk-pub-private-value"

  defp para(text),
    do: [
      %{"id" => "p-1", "type" => "paragraph", "content" => [%{"type" => "text", "value" => text}]}
    ]

  defp pub_row(slug),
    do:
      Repo.one!(
        from(d in Document,
          where: d.doc_id == ^slug and d.type == "paper" and d.dataset == @dataset
        )
      )

  defp stale_with_secret!(slug) do
    row = pub_row(slug)

    content =
      (row.content || %{})
      |> Map.put("secret", @secret)
      |> Map.put("body_html", "<p>stale old cache</p>")
      |> Map.delete("body_html_sv")

    row |> Ecto.Changeset.change(content: content) |> Repo.update!()
  end

  describe "paper with a private field, a read-only viewer, a stale cache" do
    setup %{conn: conn} do
      n = System.unique_integer([:positive])
      {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()

      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => "paper",
            "title" => "Papers",
            "visibility" => "public",
            "fields" => [
              %{"name" => "title", "title" => "Title", "type" => "string"},
              %{"name" => "secret", "title" => "Secret", "type" => "string", "private" => true}
            ]
          },
          @dataset
        )

      {:ok, role} =
        Repo.insert(Role.changeset(%Role{}, %{name: "dpsrreader#{n}", workspace_id: ws.id}))

      {:ok, _} =
        Repo.insert(
          RolePermission.changeset(%RolePermission{}, %{role_id: role.id, action: "read"})
        )

      {:ok, user} =
        Accounts.register_user(%{
          email: "dpsr-#{n}@example.com",
          password: "correct-horse-battery"
        })

      {:ok, seat} = TenancyAuth.create_membership(ws.id, user.id, "admin", "user")
      {:ok, raw} = Accounts.create_user_session_token(user)

      slug = "dpsrpaper-#{n}"

      {:ok, _} =
        Content.upsert_paper(
          Barkpark.LabelFixtures.paper_attrs(%{
            slug: slug,
            dataset: @dataset,
            title: "Paper #{n}",
            blocks: para("PUBPARA")
          })
        )

      {:ok, pub} = Content.get_document(slug, "paper", @dataset)

      {:ok, _} =
        Content.upsert_document(
          "paper",
          %{
            "doc_id" => Content.draft_id(slug),
            "title" => pub.title,
            "content" => Map.put(pub.content, "blocks", para("DRAFTPARA"))
          },
          @dataset
        )

      {:ok,
       conn: Plug.Test.init_test_session(conn, %{"user_session" => raw}),
       seat: seat,
       role: role.name,
       slug: slug,
       at: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk/paper;#{slug}"}
    end

    test "a read-only viewer opens a stale-cache published paper, and the stored row keeps the private field",
         c do
      stale_with_secret!(c.slug)

      {:ok, view, _} = live(c.conn, c.at <> @published)
      render_async(view, 5_000)
      assert has_element?(view, "[data-pane-editing] [data-desk-published-paper]")
      assert pub_row(c.slug).content["secret"] == @secret

      # Make it stale again, cut the seat to read-only, let the desk re-read.
      stale_with_secret!(c.slug)
      {:ok, _} = c.seat |> Ecto.Changeset.change(role: c.role) |> Repo.update()
      send(view.pid, :desk_refresh)
      render_async(view, 5_000)
      html = view |> element("[data-pane-editing]") |> render()
      after_viewer = pub_row(c.slug)

      # The viewer is shown the published paper, not its private field.
      assert html =~ "PUBPARA"
      refute html =~ @secret

      # The viewer's draw did write the cache back: the stored-row check is not vacuous.
      assert after_viewer.content["body_html"] != "<p>stale old cache</p>"

      assert after_viewer.content["secret"] == @secret,
             "a read-only viewer's draw of the published paper wrote its row without the private field"
    end
  end
end
