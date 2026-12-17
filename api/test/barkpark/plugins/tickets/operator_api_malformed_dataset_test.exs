defmodule Barkpark.Plugins.Tickets.OperatorApiMalformedDatasetTest do
  @moduledoc """
  The four operator actions (`inbox`, `inbox/:id`, `:id/answer`, `:id/close`)
  take an optional `dataset`. A value that is not a string — `?dataset[]=x`
  (a list), `?dataset[a]=x` (a map), or a JSON body list/map/number/boolean —
  reached the Ecto query as-is and raised `Ecto.Query.CastError` (a 500,
  #25960). It now answers `400 malformed_dataset`, the same envelope the
  attachments controller gives.
  """
  use BarkparkWeb.ConnCase, async: false

  # The Tickets plugin's routes.
  @moduletag :requires_plugins

  import Barkpark.TenancyFixtures

  alias Barkpark.{Auth, Content, Tenancy}
  alias Barkpark.Plugins.Tickets.Thread

  @prod "production"

  setup do
    ws = create_workspace!("tickets-malformed-ds-#{System.unique_integer([:positive])}")
    proj = create_project!(ws, "default")
    {:ok, _} = Tenancy.get_or_create_dataset(proj, @prod)

    for schema_def <- Barkpark.Plugins.Tickets.register_schemas([]) do
      attrs =
        schema_def
        |> Map.from_struct()
        |> Map.drop([:__meta__, :id, :inserted_at, :updated_at])
        |> Map.new(fn {k, v} -> {to_string(k), v} end)

      {:ok, _} = Content.upsert_schema(attrs, @prod, workspace_id: ws.id)
    end

    key = %{id: "key-#{@prod}", name: "Kari", workspace_id: ws.id, dataset: @prod}
    {:ok, ticket} = Thread.create(key, %{subject: "TICKET-ONE", body: "hello"})

    raw = "tickets-malformed-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "operator", @prod, ["read", "write", "admin"], ws.id, [])

    {:ok, ws: ws, raw: raw, id: Content.published_id(ticket.doc_id)}
  end

  defp operator(raw), do: scoped_conn() |> put_req_header("authorization", "Bearer " <> raw)

  defp json_post(raw, path, body) do
    operator(raw)
    |> put_req_header("content-type", "application/json")
    |> post(path, Jason.encode!(body))
  end

  defp assert_malformed(conn) do
    body = json_response(conn, 400)
    assert get_in(body, ["error", "details", "reason"]) == "malformed_dataset"
    assert get_in(body, ["error", "code"]) == "malformed"
  end

  defp stored(ws, id) do
    {:ok, ticket} = Thread.get_for_operator(id, @prod, workspace_id: ws.id)
    ticket
  end

  for {label, query} <- [{"list", "dataset[]=x"}, {"map", "dataset[a]=x"}] do
    describe "a #{label} ?#{query}" do
      test "inbox answers 400 malformed_dataset", %{raw: raw} do
        operator(raw) |> get("/v1/tickets/inbox?" <> unquote(query)) |> assert_malformed()
      end

      test "inbox/:id answers 400 malformed_dataset", %{raw: raw, id: id} do
        operator(raw) |> get("/v1/tickets/inbox/#{id}?" <> unquote(query)) |> assert_malformed()
      end

      test "answer and close answer 400 and change nothing", %{ws: ws, raw: raw, id: id} do
        before = stored(ws, id)

        raw
        |> json_post("/v1/tickets/#{id}/answer?" <> unquote(query), %{body: "hi"})
        |> assert_malformed()

        operator(raw) |> post("/v1/tickets/#{id}/close?" <> unquote(query)) |> assert_malformed()

        assert stored(ws, id).content == before.content
      end
    end
  end

  describe "a non-string JSON body dataset" do
    for {label, value} <- [
          {"list", ["x"]},
          {"map", %{"a" => "x"}},
          {"number", 1},
          {"boolean", true}
        ] do
      test "answer and close refuse a #{label}", %{ws: ws, raw: raw, id: id} do
        before = stored(ws, id)
        value = unquote(Macro.escape(value))

        raw
        |> json_post("/v1/tickets/#{id}/answer", %{body: "hi", dataset: value})
        |> assert_malformed()

        raw |> json_post("/v1/tickets/#{id}/close", %{dataset: value}) |> assert_malformed()

        assert stored(ws, id).content == before.content
      end
    end
  end

  describe "a string dataset still works (control)" do
    test "inbox and inbox/:id read it", %{raw: raw, id: id} do
      assert operator(raw) |> get("/v1/tickets/inbox?dataset=#{@prod}") |> response(200) =~
               "TICKET-ONE"

      assert operator(raw) |> get("/v1/tickets/inbox/#{id}?dataset=#{@prod}") |> response(200)
      assert operator(raw) |> get("/v1/tickets/inbox/#{id}?dataset=staging") |> response(404)
    end

    test "answer then close in the named dataset", %{raw: raw, id: id} do
      assert raw
             |> json_post("/v1/tickets/#{id}/answer", %{body: "hi", dataset: @prod})
             |> response(200)

      assert raw |> json_post("/v1/tickets/#{id}/close", %{dataset: @prod}) |> response(200)
    end

    test "no dataset defaults to production", %{raw: raw, id: id} do
      assert operator(raw) |> get("/v1/tickets/inbox") |> response(200) =~ "TICKET-ONE"
      assert operator(raw) |> get("/v1/tickets/inbox/#{id}") |> response(200)
    end
  end
end
