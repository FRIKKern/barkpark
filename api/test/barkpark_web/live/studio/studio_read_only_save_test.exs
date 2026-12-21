defmodule BarkparkWeb.Studio.StudioReadOnlySaveTest do
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Content, TenancyFixtures}
  alias BarkparkWeb.Studio.StudioLive.PostIdentity

  @dataset "production"
  @type_name "studio_lock"
  @id "studio-lock"
  @content %{
    "source" => "import",
    "tags" => ["one", "two"],
    "details" => %{"fixed" => "original", "note" => "before"}
  }

  setup do
    {workspace, _project} = TenancyFixtures.ensure_default_scope!()

    fields = [
      %{"name" => "title", "type" => "string"},
      %{"name" => "source", "type" => "string", "readOnly" => true},
      %{
        "name" => "tags",
        "type" => "arrayOf",
        "of" => %{"type" => "string"},
        "readOnly" => true
      },
      %{
        "name" => "details",
        "type" => "object",
        "fields" => [
          %{"name" => "fixed", "type" => "string", "readOnly" => true},
          %{"name" => "note", "type" => "string"}
        ]
      }
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => @type_name, "title" => "Studio lock", "fields" => fields},
        @dataset
      )

    {:ok, _} =
      Content.create_document(
        @type_name,
        %{"doc_id" => @id, "title" => "Original", "content" => @content},
        @dataset
      )

    %{workspace: workspace}
  end

  for {name, change} <- [
        {"source", %{"source" => "manual"}},
        {"tags", %{"tags" => %{"0" => "different"}}},
        {"details.fixed", %{"details" => %{"fixed" => "different", "note" => "before"}}}
      ] do
    @tag change: change
    test "a writer cannot change #{name} through Save", ctx do
      view = open(ctx, ~w(read write))
      original = draft()
      save(view, ctx.change)

      stored = draft()
      assert stored.content == @content
      assert stored.rev == original.rev
      assert assigns_of(view).save_status == "Save failed"
    end
  end

  test "autosave checks the published value before creating the first draft", ctx do
    {:ok, _} = Content.publish_document(@id, @type_name, @dataset)
    view = open(ctx, ~w(read write))

    render_change(view, "autosave", %{
      "_target" => ["doc", "source"],
      "_bp_doc" => PostIdentity.value(@dataset, @type_name, @id),
      "doc" => %{"source" => "manual"}
    })

    assert {:error, :not_found} = Content.get_document("drafts." <> @id, @type_name, @dataset)
    assert assigns_of(view).save_status == "Save failed"

    save(view, Map.put(@content, "title", "Edited"))
    assert draft().title == "Edited"
    assert draft().content == @content
  end

  test "a writer can resubmit stored values and edit an unlocked sibling", ctx do
    view = open(ctx, ~w(read write))
    fields = Map.put(@content, "tags", %{"0" => "one", "1" => "two"})

    save(view, fields)
    assert assigns_of(view).save_status == "Saved"
    assert draft().content == @content

    save(view, put_in(fields, ["details", "note"], "after"))
    assert assigns_of(view).save_status == "Saved"
    assert draft().content == put_in(@content, ["details", "note"], "after")
  end

  test "a workspace admin can change the same fields under ruling #35", ctx do
    view = open(ctx, ~w(read write admin))

    save(view, %{
      "source" => "manual",
      "tags" => %{"0" => "different"},
      "details" => %{"fixed" => "different", "note" => "before"}
    })

    assert assigns_of(view).save_status == "Saved"

    assert draft().content == %{
             "source" => "manual",
             "tags" => ["different"],
             "details" => %{"fixed" => "different", "note" => "before"}
           }
  end

  test "accepting a value reference baseline respects the host paper's locked blocks", ctx do
    {:ok, _} = Content.publish_document(@id, @type_name, @dataset)
    slug = "studio-locked-baseline"

    fields = [
      %{
        "name" => "blocks",
        "type" => "arrayOf",
        "of" => %{"type" => "object"},
        "readOnly" => true
      }
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "paper", "title" => "Papers", "fields" => fields},
        @dataset
      )

    params = %{"target" => @id, "field" => "source", "fallback" => "old"}

    node =
      Map.merge(params, %{
        "type" => "valueref",
        "children" => [%{"type" => "text", "value" => "old"}]
      })

    blocks = [%{"id" => "intro", "type" => "paragraph", "content" => [node]}]

    {:ok, paper} =
      Content.upsert_paper(
        Barkpark.LabelFixtures.paper_attrs(%{slug: slug, dataset: @dataset, blocks: blocks})
      )

    # Paper edits write a live row. A draft-only token would fail the publish gate first.
    writer = open(ctx, ~w(read write publish), "paper/#{slug}")
    assert assigns_of(writer).caps.publish
    render_click(writer, "valueref-accept-baseline", params)
    stored = Content.get_paper(slug, @dataset)
    assert stored.rev == paper.rev
    assert stored.content["blocks"] == paper.content["blocks"]
    assert assigns_of(writer).flash["error"] == "Accept baseline failed"

    admin = open(ctx, ~w(read write admin), "paper/#{slug}")
    render_click(admin, "valueref-accept-baseline", params)
    updated = Content.get_paper(slug, @dataset)
    assert [%{"content" => [%{"fallback" => "import"}]}] = updated.content["blocks"]
  end

  defp open(ctx, permissions) do
    view = open(ctx, permissions, "open/#{@type_name}/#{@id}")
    assert has_element?(view, "#editor-form")
    view
  end

  defp open(ctx, permissions, path) do
    token = Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(token, "studio-lock", @dataset, permissions, ctx.workspace.id)
    conn = Plug.Test.init_test_session(ctx.conn, %{"api_token" => token})
    {:ok, view, _} = live(conn, scoped_studio("/d/#{@dataset}/studio/#{path}"))
    render_async(view, 5_000)
    assert assigns_of(view).caps.write
    assert assigns_of(view).caps.admin == "admin" in permissions
    view
  end

  defp assigns_of(view), do: :sys.get_state(view.pid).socket.assigns

  defp save(view, fields) do
    identity = PostIdentity.value(@dataset, @type_name, @id)
    render_submit(view, "save", %{"_bp_doc" => identity, "doc" => fields})
  end

  defp draft do
    {:ok, doc} = Content.get_document("drafts." <> @id, @type_name, @dataset)
    doc
  end
end
