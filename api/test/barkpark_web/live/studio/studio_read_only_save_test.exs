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

  defp open(ctx, permissions) do
    token = Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(token, "studio-lock", @dataset, permissions, ctx.workspace.id)
    conn = Plug.Test.init_test_session(ctx.conn, %{"api_token" => token})
    {:ok, view, _} = live(conn, scoped_studio("/d/#{@dataset}/studio/open/#{@type_name}/#{@id}"))
    render_async(view, 5_000)
    assert has_element?(view, "#editor-form")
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
