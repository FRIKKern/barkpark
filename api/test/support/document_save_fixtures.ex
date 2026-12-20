defmodule Barkpark.DocumentSaveFixtures do
  @moduledoc false

  import Phoenix.ConnTest
  import Plug.Conn
  import BarkparkWeb.ConnCase, only: [scoped_conn: 0]

  alias Barkpark.{Auth, Content, TenancyFixtures}

  @endpoint BarkparkWeb.Endpoint

  def seed(dataset, ws, project) do
    scope = [workspace_id: ws.id, project_id: project.id]
    name = "settlementpost"

    fields =
      for key <- ~w(body intro description field_revs blocks) do
        %{"name" => key, "title" => key, "type" => "richText", "editor" => "blocks"}
      end

    fields = [%{"name" => "title", "title" => "Title", "type" => "string"} | fields]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => name, "title" => "Article", "visibility" => "public", "fields" => fields},
        dataset,
        scope
      )

    attrs = %{"title" => "Article", "blocks" => [para("Meet")]}
    {:ok, draft} = Content.create_document(name, attrs, dataset, scope)
    id = String.replace_prefix(draft.doc_id, "drafts.", "")
    {:ok, _} = Content.publish_document(id, name, dataset, scope)
    {:ok, doc} = Content.get_document(id, name, dataset, scope)
    {raw, token} = service(ws, dataset)
    flat = "/v1/data/doc/#{dataset}/#{name}/#{id}"

    %{
      ws: ws,
      project: project,
      dataset: dataset,
      scope: scope,
      doc: doc,
      rev: doc.rev,
      raw: raw,
      token: token,
      flat: flat,
      base: "/w/#{ws.slug}/p/#{project.slug}" <> flat
    }
  end

  def setup_save(_) do
    {ws, project} = TenancyFixtures.ensure_default_scope!()
    seed("test", ws, project)
  end

  def service(ws, dataset, opts \\ []) do
    raw = Ecto.UUID.generate()
    {:ok, token} = Auth.create_token(raw, "Editor", dataset, ["read", "write"], ws.id, opts)
    {raw, token}
  end

  def para(text),
    do: %{
      "id" => "p1",
      "type" => "paragraph",
      "content" => [%{"type" => "text", "value" => text}]
    }

  def patch(text),
    do: %{"op" => "patch-block", "id" => "p1", "patch" => Map.take(para(text), ["content"])}

  def batch(id, rev, text \\ "Meet today"),
    do: %{"requestId" => id, "save" => %{"ifRev" => rev, "ops" => [patch(text)]}}

  def client(%{session: raw}) do
    scoped_conn()
    |> Plug.Test.init_test_session(%{"user_session" => raw})
    |> put_req_header("x-requested-with", "bp-studio")
  end

  def client(%{raw: raw}), do: put_req_header(scoped_conn(), "authorization", "Bearer #{raw}")

  def submit(ctx, path, body, headers \\ []) do
    Enum.reduce(headers, client(ctx), fn {k, v}, conn -> put_req_header(conn, k, v) end)
    |> put_req_header("content-type", "application/json")
    |> post(path, Jason.encode!(body))
  end

  def result(conn), do: json_response(conn, 200)["result"]
  def open_id(ctx, path), do: result(submit(ctx, path <> "/open", %{}))["next"]
  def settle(ctx, path, id), do: submit(ctx, path <> "/settle", %{"requestId" => id})
  def close_id(ctx, path, id), do: submit(ctx, path <> "/close", %{"requestId" => id})

  def read(ctx, perspective \\ "drafts") do
    client(ctx) |> get(ctx.base <> "?perspective=" <> perspective) |> result()
  end
end
