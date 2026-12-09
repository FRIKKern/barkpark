defmodule BarkparkWeb.DeskCommentsFixtures do
  @moduledoc """
  A desk with a document to comment on, for the field comments tests
  (`Desk.FieldComments`, `Desk.CommentsPanel`): a type with a title, an
  excerpt and a flag, two documents of it, an admin session, and TanStack's
  comment schema (`fixtures/barkpark-schema/studioComment.json` in
  barkpark-studio).
  """
  import ExUnit.Assertions
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy

  @endpoint BarkparkWeb.Endpoint
  @dataset "production"
  @form "[data-pane-editing] #editor-form"

  @doc "The type, two documents of it and an admin session; the desk's URL for the first."
  def desk_setup(conn, prefix) do
    n = System.unique_integer([:positive])
    type = "#{prefix}_#{n}"
    f = fn name, t -> %{"name" => name, "title" => String.capitalize(name), "type" => t} end

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Comment #{type}",
          "visibility" => "public",
          "fields" => [f.("title", "string"), f.("excerpt", "text"), f.("flag", "boolean")]
        },
        @dataset
      )

    id = "#{prefix}-#{n}"
    {:ok, _} = Content.create_document(type, %{"doc_id" => id, "title" => "Target"}, @dataset)

    {:ok, _} =
      Content.create_document(type, %{"doc_id" => id <> "-b", "title" => "Other"}, @dataset)

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "desk-#{prefix}-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "desk-#{prefix}", @dataset, ~w(read write admin), ws_id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})
    root = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio"

    %{
      conn: conn,
      raw: raw,
      type: type,
      id: id,
      desk: "#{root}/_desk/#{type};#{id}",
      ws: ws,
      project: proj
    }
  end

  @doc "TanStack's comment schema: read seats may create comments through the API."
  def comment_schema!(
        scope \\ [],
        field_visibility \\ %{},
        reader_writes \\ %{"create" => true, "patchFields" => ["state"]}
      ) do
    fields =
      for {name, t} <- [
            {"documentId", "string"},
            {"documentType", "string"},
            {"fieldPath", "string"},
            {"threadId", "string"},
            {"parentCommentId", "string"},
            {"state", "string"},
            {"message", "text"},
            {"mentions", "tags"},
            {"authorEmail", "string"},
            {"createdAt", "string"}
          ],
          do: Map.merge(%{"name" => name, "type" => t}, Map.get(field_visibility, name, %{}))

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "studioComment",
          "title" => "Studio comment",
          "visibility" => "private",
          "readerWrites" => reader_writes,
          "fields" => fields
        },
        @dataset,
        scope
      )
  end

  @doc "The desk at `c.desk`, once its form is drawn."
  def desk(c, url \\ nil) do
    {:ok, view, _html} = live(c.conn, url || c.desk)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, @form) end)
    view
  end

  @doc "The composer's send, the field written as the browser writes it."
  def send_comment(view, field, message) do
    view
    |> form("#field-comment-composer form", %{"message" => message})
    |> render_submit(%{"field" => field})
  end

  @doc "A comment stored as TanStack writes one (a reply when `parent` is given)."
  def stored_comment!(c, field, message, opts \\ []) do
    id = Keyword.get(opts, :id, "comment-" <> Ecto.UUID.generate())
    parent = Keyword.get(opts, :parent)

    doc =
      %{
        "_id" => id,
        "_type" => "studioComment",
        "documentId" => Keyword.get(opts, :document, c.id),
        "documentType" => c.type,
        "fieldPath" => field,
        "threadId" => parent || id,
        "message" => message,
        "mentions" => [],
        "authorEmail" => Keyword.get(opts, :author),
        "createdAt" => "2026-12-01T10:00:00.000Z"
      }
      |> Map.merge(if parent, do: %{"parentCommentId" => parent}, else: %{"state" => "open"})

    {:ok, _} =
      Content.apply_mutations(
        [%{"create" => doc}, %{"publish" => %{"id" => id, "type" => "studioComment"}}],
        @dataset,
        Keyword.get(opts, :scope, [])
      )

    id
  end

  @doc "A comment's stored state, published."
  def state_of(id, scope \\ []) do
    {:ok, doc} = Content.get_document(id, "studioComment", @dataset, scope)
    doc.content["state"]
  end

  def eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)
end
