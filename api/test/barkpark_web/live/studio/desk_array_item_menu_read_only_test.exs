defmodule BarkparkWeb.Studio.DeskArrayItemMenuReadOnlyTest do
  @moduledoc """
  #26963: a read-only document's array item menu (`ArrayItemMenu`). A viewer
  whose seat may only read gets the document's fields in a disabled fieldset
  (`Desk.ReadonlyFields`), where no button can be pressed. Each item's "…"
  stays reachable there, as a `role="button"` span, with Copy only (a read);
  Remove, Duplicate and the two adds (writes) are not drawn.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Accounts
  alias Barkpark.Content
  alias Barkpark.Repo
  alias Barkpark.Tenancy
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias Barkpark.Tenancy.{Members, Role, RolePermission}

  @dataset "production"
  @ro ~s([data-pane-editing] fieldset#dk-readonly-fields[disabled] #editor-form)

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "daro-#{n}", name: "Item menu read-only #{n}"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "default", name: "Default"})
    scope = [workspace_id: ws.id, project_id: proj.id]

    # A read-only custom role: no built-in role lacks `write`.
    {:ok, role} = Repo.insert(Role.changeset(%Role{}, %{name: "reader", workspace_id: ws.id}))

    {:ok, _} =
      Repo.insert(
        RolePermission.changeset(%RolePermission{}, %{role_id: role.id, action: "read"})
      )

    email = "daro-#{n}@example.com"
    {:ok, user} = Accounts.register_user(%{email: email, password: "correct-horse-battery"})
    {:ok, _} = TenancyAuth.create_membership(ws.id, user.id, "admin", "user")
    {:ok, raw} = Accounts.create_user_session_token(user)

    type = "daro_#{n}"
    id = "daro-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Item menu #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "links",
              "title" => "Links",
              "type" => "arrayOf",
              "of" => %{
                "type" => "composite",
                "fields" => [%{"name" => "label", "title" => "Label", "type" => "string"}]
              }
            }
          ]
        },
        @dataset,
        scope
      )

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => id,
          "title" => "Items",
          "links" => [
            %{"_key" => "l1", "label" => "First link"},
            %{"_key" => "l2", "label" => "Second link"}
          ]
        },
        @dataset,
        scope
      )

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"user_session" => raw}),
     ws: ws,
     user: user,
     at: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk/#{type};#{id}"}
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  defp row(key), do: ~s(#{@ro} li[data-item-path='links[_key=="#{key}"]'])

  # The admin opens the document; the seat is then cut to the read-only role.
  defp read_only(c) do
    {:ok, view, _} = live(c.conn, c.at)
    render_async(view, 5_000)
    refute has_element?(view, "#dk-readonly-fields[disabled]")

    {:ok, _} = Members.update_role(c.ws.id, %{type: :user, id: c.user.id}, "reader")
    :sys.get_state(view.pid)
    assert eventually(fn -> has_element?(view, row("l1")) end)
    view
  end

  test "a read-only document's item menu is reachable and offers Copy, and no write", c do
    view = read_only(c)
    menu_id = ~s(links[_key=="l1"]-menu)

    opener =
      ~s(#{row("l1")} span[role="button"][tabindex="0"][aria-haspopup="menu"][aria-label="Item actions"][data-desk-item-menu-opener='#{menu_id}'])

    assert has_element?(view, opener)
    # No <button>: the disabled fieldset would make it unpressable.
    refute has_element?(view, ~s(#{row("l1")} button.dk-item-menu-button))

    menu = ~s(#{row("l1")} [role="menu"][popover][id='#{menu_id}'])

    assert has_element?(
             view,
             ~s(#{menu} div[role="menuitem"][data-desk-item-action="copy"]),
             "Copy"
           )

    for write <- ~w(remove duplicate add-before add-after),
        do: refute(has_element?(view, ~s(#{row("l1")} [data-desk-item-action="#{write}"])), write)

    view
    |> element(~s(#{menu} [data-desk-item-action="copy"]))
    |> render_click(%{"field" => "links"})

    assert_push_event(view, "desk:field-copied", %{field: "links", json: json, text: text})
    assert text =~ "First link"

    assert %{"valuePath" => ["links", %{"_key" => "l1"}], "value" => [%{"_key" => "l1"}]} =
             Jason.decode!(json)
  end
end
