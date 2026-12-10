defmodule BarkparkWeb.Studio.AuthoredStatusTest do
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Content, TenancyFixtures}
  alias BarkparkWeb.Studio.StudioLive.PostIdentity

  @dataset "production"
  @type_name "stock_record"
  @id "studio-stock"

  setup %{conn: conn} do
    {workspace, project} = TenancyFixtures.ensure_default_scope!()
    token = "studio-authored-status"
    {:ok, _} = Auth.create_token(token, token, @dataset, ~w(read write admin), workspace.id)

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Stock record",
          "fields" => [
            %{"name" => "title", "type" => "string"},
            %{
              "name" => "status",
              "type" => "select",
              "options" => ~w(in_stock archived published)
            }
          ]
        },
        @dataset
      )

    {:ok, _} =
      Content.create_document(
        @type_name,
        %{"doc_id" => @id, "title" => "Stock record", "content" => %{"status" => "in_stock"}},
        @dataset
      )

    conn = Plug.Test.init_test_session(conn, %{"api_token" => token})
    base = "/w/#{workspace.slug}/p/#{project.slug}/d/#{@dataset}/studio"
    %{conn: conn, path: "#{base}/#{@type_name}/#{@id}"}
  end

  test "save writes the authored status without changing the draft lifecycle", ctx do
    view = open(ctx)

    save(view, %{"status" => "archived"})

    assert {:ok, %{status: "draft", content: %{"status" => "archived"}}} =
             Content.get_document("drafts." <> @id, @type_name, @dataset)

    save(view, %{"status" => "published"})

    assert {:ok, %{status: "draft", content: %{"status" => "published"}}} =
             Content.get_document("drafts." <> @id, @type_name, @dataset)
  end

  test "Studio reads an existing authored status and preserves it on save and publish", ctx do
    view = open(ctx)

    assert has_element?(
             view,
             ~s(#editor-form select[name="doc[status]"] option[value="in_stock"][selected])
           )

    save(view, %{"title" => "Warehouse stock", "status" => "in_stock"})

    assert {:ok, %{title: "Warehouse stock", content: %{"status" => "in_stock"}}} =
             Content.get_document("drafts." <> @id, @type_name, @dataset)

    assert {:ok, %{status: "published", content: %{"status" => "in_stock"}}} =
             Content.publish_document(@id, @type_name, @dataset)
  end

  defp open(ctx) do
    {:ok, view, _html} = live(ctx.conn, ctx.path)
    render_async(view, 5_000)
    assert has_element?(view, "#editor-form")
    view
  end

  defp save(view, fields) do
    identity = PostIdentity.value(@dataset, @type_name, @id)
    render_submit(view, "save", %{"_bp_doc" => identity, "doc" => fields})
  end
end
