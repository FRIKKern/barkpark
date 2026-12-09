defmodule BarkparkWeb.Studio.Desk.ViewerRestore.RowDigestTest do
  use Barkpark.DataCase, async: false

  import Phoenix.Component, only: [assign: 3]

  alias Barkpark.Accounts
  alias Barkpark.Content
  alias Barkpark.Content.CallerContext
  alias Barkpark.TenancyFixtures
  alias BarkparkWeb.Studio.Desk.EditorHost

  @dataset "production"

  for {description, owner_wrapper} <- [
        {"an empty wrapper", %{}},
        {"a wrapper with a visible sibling", %{"note" => "Owner can see this"}}
      ] do
    @tag owner_wrapper: owner_wrapper
    test "re-clamping #{description} preserves row identity on promotion", %{
      owner_wrapper: owner_wrapper
    } do
      {workspace, project} = TenancyFixtures.ensure_default_scope!()
      scope = [workspace_id: workspace.id, project_id: project.id]
      type = "viewer_restore_wrapper"

      {:ok, user} =
        Accounts.register_user(%{
          email: "viewer-restore-owner@example.com",
          password: "correct-horse-battery"
        })

      owner = CallerContext.from_user(user.id, roles: ["reader"], load_grants: false)
      anonymous = CallerContext.anonymous()
      writer = %{owner | is_admin: true, roles: ["admin"]}
      writer_scope = Keyword.put(scope, :caller_context, writer)

      {:ok, schema} =
        Content.upsert_schema(
          %{
            "name" => type,
            "title" => "Viewer restore wrapper",
            "visibility" => "public",
            "owner_scoped" => true,
            "fields" => [
              %{
                "name" => "items",
                "type" => "arrayOf",
                "of" => [
                  %{
                    "type" => "object",
                    "name" => "row",
                    "fields" => [
                      %{"name" => "label", "type" => "string"},
                      %{"name" => "public", "type" => "string"},
                      %{
                        "name" => "wrapper",
                        "type" => "object",
                        "visibility" => "owner_only",
                        "fields" => [
                          %{"name" => "secret", "type" => "string", "private" => true},
                          %{"name" => "note", "type" => "string"}
                        ]
                      }
                    ]
                  }
                ]
              }
            ]
          },
          @dataset,
          scope
        )

      row = %{"label" => "Same", "public" => "Original", "wrapper" => owner_wrapper}
      row_a = put_in(row, ["wrapper", "secret"], "Secret A")
      row_b = put_in(row, ["wrapper", "secret"], "Secret B")

      {:ok, doc} =
        Content.create_document(
          type,
          %{
            "title" => "Wrapper",
            "owner_id" => user.id,
            "content" => %{"items" => [row_a, row_b]}
          },
          @dataset,
          writer_scope
        )

      assert doc.owner_id == user.id

      socket = %Phoenix.LiveView.Socket{
        assigns: %{
          __changed__: %{},
          editing: {@dataset, type, doc.doc_id},
          editor_doc: doc,
          editor_schema: schema,
          editor_form: %{"items" => [row_a, %{row_b | "label" => "Edited B"}]},
          scope: writer_scope
        }
      }

      as_owner = clamp(socket, owner)
      assert as_owner.assigns.editor_doc.content["items"] == [row, row]

      reclamped = clamp(as_owner, anonymous)

      assert reclamped.assigns.editor_form["items"] == [
               Map.delete(row, "wrapper"),
               row |> Map.delete("wrapper") |> Map.put("label", "Edited B")
             ]

      row_b = %{row_b | "public" => "Updated B"}
      row_a = %{row_a | "public" => "Updated A"}

      {1, _} =
        from(d in Content.Document, where: d.id == ^doc.id)
        |> Repo.update_all(set: [content: %{"items" => [row_b, row_a]}])

      expected = [%{row_b | "label" => "Edited B"}, row_a]
      %{salt: salt} = reclamped_tags = reclamped.assigns.desk_row_tags
      direct = socket |> assign(:desk_row_tags, %{salt: salt}) |> clamp(anonymous)
      assert {:ok, direct_restored} = EditorHost.restore_for_writer(direct, anonymous)
      assert direct_restored.assigns.editor_form["items"] == expected

      assert {:ok, restored} = EditorHost.restore_for_writer(reclamped, anonymous)
      assert restored.assigns.desk_viewer == nil
      assert restored.assigns.editor_form["items"] == expected
      assert reclamped_tags.base_tags == direct.assigns.desk_row_tags.base_tags
      assert reclamped_tags.shallow_tags == direct.assigns.desk_row_tags.shallow_tags
    end
  end

  defp clamp(socket, viewer) do
    socket
    |> assign(:desk_viewer, viewer)
    |> EditorHost.clamp_for_viewer(viewer)
  end
end
