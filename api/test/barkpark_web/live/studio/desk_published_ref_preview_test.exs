defmodule BarkparkWeb.Studio.DeskPublishedRefPreviewTest do
  @moduledoc """
  task-dc7869e8f689d9cc: at `?perspective=published` a list row whose
  preview reads through a reference (`subtitle: "author.name"`) reads the
  published target only, as the TanStack Studio's `publishedListQuery`. A
  target that was never published is drawn as missing, the same as a
  reference to no document at all, not with its draft's name. The drafts
  perspective keeps showing the draft (J23).
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy

  @dataset "production"
  @published "?perspective=published"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    author = "prp_author_#{n}"
    post = "prp_post_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => author,
          "title" => "PRP authors",
          "visibility" => "public",
          "list_preview" => %{"title" => "name"},
          "fields" => [%{"name" => "name", "title" => "Name", "type" => "string"}]
        },
        @dataset
      )

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => post,
          "title" => "PRP posts",
          "visibility" => "public",
          "list_preview" => %{"title" => "title", "subtitle" => "author.name"},
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "author", "title" => "Author", "type" => "reference", "to" => [author]}
          ]
        },
        @dataset
      )

    pub = "prp-pub-#{n}"
    never = "prp-never-#{n}"

    {:ok, _} =
      Content.create_document(
        author,
        %{"doc_id" => pub, "content" => %{"name" => "Pub Name"}},
        @dataset
      )

    {:ok, _} = Content.publish_document(pub, author, @dataset)

    # Never published: only its draft exists.
    {:ok, _} =
      Content.upsert_document(
        author,
        %{"doc_id" => Content.draft_id(never), "content" => %{"name" => "Draft Only Name"}},
        @dataset
      )

    for {i, ref} <- [{"pub", pub}, {"never", never}, {"gone", "prp-gone-#{n}"}] do
      id = "prp-post-#{i}-#{n}"

      {:ok, _} =
        Content.create_document(
          post,
          %{
            "doc_id" => id,
            "title" => "Post #{i}",
            "content" => %{"author" => %{"_ref" => ref, "_type" => "reference"}}
          },
          @dataset
        )

      {:ok, _} = Content.publish_document(id, post, @dataset)
    end

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "desk-prp-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "desk-prp", @dataset, ~w(read write admin), ws_id)

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
     base: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk",
     post: post}
  end

  # The list's rows once its read has landed: %{title => row html without its href}.
  defp rows(view) do
    eventually(fn ->
      rows =
        view
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query(~s(a[data-testid="pane-item"]))
        |> Map.new(fn a ->
          frag = LazyHTML.from_fragment(LazyHTML.to_html(a))
          title = frag |> LazyHTML.query(".dk-row-title") |> LazyHTML.text() |> String.trim()
          sub = frag |> LazyHTML.query(".dk-row-sub") |> LazyHTML.text() |> String.trim()
          {title, sub}
        end)

      map_size(rows) == 3 && rows
    end)
  end

  defp eventually(fun, tries \\ 100) do
    case fun.() do
      falsy when falsy in [nil, false] and tries > 0 ->
        Process.sleep(20)
        eventually(fun, tries - 1)

      result ->
        result
    end
  end

  test "published: a never-published target is drawn missing, not with its draft's name", c do
    {:ok, view, _html} = live(c.conn, "#{c.base}/#{c.post}#{@published}")
    rows = rows(view)

    assert rows["Post pub"] == "Pub Name"
    refute rows["Post never"] =~ "Draft Only Name"
    # Drawn as a reference to no document at all.
    assert rows["Post never"] == rows["Post gone"]
    refute render(view) =~ "Draft Only Name"
  end

  test "drafts (control): the never-published target shows its draft's name", c do
    {:ok, view, _html} = live(c.conn, "#{c.base}/#{c.post}")
    rows = rows(view)

    assert rows["Post pub"] == "Pub Name"
    assert rows["Post never"] == "Draft Only Name"
  end
end
