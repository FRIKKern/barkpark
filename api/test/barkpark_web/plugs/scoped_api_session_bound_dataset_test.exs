defmodule BarkparkWeb.Plugs.ScopedApiSessionBoundDatasetTest do
  @moduledoc """
  #26186 — a dataset-bound token that reaches a scoped API route by the Studio
  session cookie is held to its dataset when the request names none.

  The bearer arm of `:scoped_api_optional_credential` (`OptionalToken`) runs
  `BoundDataset.resolve/2`; the cookie arm (`OptionalSessionToken`) did not,
  and `ResolveWorkspace` refuses only a NAMED other dataset. So a bound token in
  the session, naming no dataset, fell to the controller's own handling.

  The fill runs on the API pipelines only. `OptionalSessionToken` also runs on
  browser pipelines, where a filled `conn.params["dataset"]` would make a
  LiveView's dead render and its connected mount disagree, so the browser
  controls below pin that those conns are untouched.

  Shown on `POST /w/:ws/p/:proj/v1/preview-tokens` (`:scoped_api`, no token
  plug of its own): a request naming no dataset answered 422 "dataset is
  required" for a bound session token, and now mints for the token's dataset.
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.TenancyFixtures

  alias Barkpark.Auth

  @own "bound-own"
  @other "production"

  setup do
    ws = create_workspace!("sess-bound-#{System.unique_integer([:positive])}")
    _proj = create_project!(ws, "default")
    {:ok, ws: ws}
  end

  defp session_token(ws, opts) do
    raw = "sess-bound-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "sess bound", @own, ["read", "write", "admin"], ws.id, opts)
    scoped_conn() |> Plug.Test.init_test_session(%{"api_token" => raw})
  end

  defp mint(conn, ws, body) do
    conn
    |> put_req_header("x-requested-with", "XMLHttpRequest")
    |> put_req_header("content-type", "application/json")
    |> post("/w/#{ws.slug}/p/default/v1/preview-tokens", Jason.encode!(body))
  end

  describe "a session-cookie token on a scoped API route" do
    test "a dataset-bound token naming no dataset lands on its own dataset", %{ws: ws} do
      resp = ws |> session_token(dataset_bound: true) |> mint(ws, %{})

      assert resp.status == 201,
             "expected a mint for #{@own}, got #{resp.status} #{resp.resp_body}"

      assert Jason.decode!(resp.resp_body)["dataset"] == @own
      assert resp.params["dataset"] == @own
    end

    test "a dataset-bound token naming another dataset is refused", %{ws: ws} do
      resp = ws |> session_token(dataset_bound: true) |> mint(ws, %{"dataset" => @other})

      assert resp.status == 403
      assert Jason.decode!(resp.resp_body)["error"]["reason"] == "dataset_not_bound"
    end

    test "an unbound token is untouched (control)", %{ws: ws} do
      resp = ws |> session_token([]) |> mint(ws, %{})

      assert resp.status == 422
      refute Map.has_key?(resp.params, "dataset")

      resp = ws |> session_token([]) |> mint(ws, %{"dataset" => @other})
      assert resp.status == 201
      assert Jason.decode!(resp.resp_body)["dataset"] == @other
    end
  end

  describe "browser pipelines are not filled (control)" do
    test "the workspace browser redirect leaves params alone", %{ws: ws} do
      conn = ws |> session_token(dataset_bound: true) |> get("/w/#{ws.slug}")

      assert conn.status in [301, 302]
      refute Map.has_key?(conn.params, "dataset")
    end

    @tag :requires_plugins
    test "a scoped Studio LiveView's dead render leaves params alone", %{ws: ws} do
      conn =
        ws |> session_token(dataset_bound: true) |> get("/w/#{ws.slug}/p/default/studio/tickets")

      assert conn.status == 200
      refute Map.has_key?(conn.params, "dataset")
      refute Map.has_key?(conn.private, :bound_dataset_filled)
    end
  end
end
