defmodule BarkparkWeb.EndpointJsonHeapTest do
  @moduledoc """
  Plug 1.20.5 limits the heap a JSON body may use while it is decoded. Its
  default is too low for the batches the document data routes accept. The
  endpoint raises the limit with the body cap of the route.
  """
  use BarkparkWeb.ConnCase, async: true

  alias BarkparkWeb.Endpoint

  @data_paths ["/v1/data/mutate/production", "/w/default/p/default/v1/data/mutate/production"]

  # About 5 MB of small objects.
  defp dense_body,
    do: IO.iodata_to_binary([~s({"mutations":[), Enum.intersperse(rows(), ","), "]}"])

  defp rows, do: List.duplicate(~s({"a":1}), 625_000)

  defp post_json(conn, path, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post(path, body)
  end

  test "Plug's own limit refuses this body" do
    conn =
      Plug.Test.conn(:post, "/", dense_body())
      |> put_req_header("content-type", "application/json")

    assert_raise Plug.Parsers.RequestTooLargeError, ~r/max_parse_heap_size/, fn ->
      Plug.Parsers.call(
        conn,
        Plug.Parsers.init(parsers: [:json], json_decoder: Jason, length: 30_000_000)
      )
    end
  end

  # With no token each route gives its own answer, and only once the body is
  # decoded: the flat one asks for a token, the scoped one for a member of the
  # workspace (`ResolveWorkspace` runs before the token check).
  test "the data routes decode it, and go on to their own access check", %{conn: conn} do
    {%{slug: "default"}, %{slug: "default"}} = Barkpark.TenancyFixtures.ensure_default_scope!()
    [flat, scoped] = @data_paths

    assert %{"error" => %{"code" => "unauthorized"}} =
             conn |> post_json(flat, dense_body()) |> json_response(401)

    assert %{"error" => %{"code" => "forbidden", "reason" => "not_a_member"}} =
             conn |> post_json(scoped, dense_body()) |> json_response(403)
  end

  # Both bodies go to a route that takes 3 MiB, and are refused before its token check.
  test "a refusal names the limit that was passed: memory, or size", %{conn: conn} do
    path = "/v1/plugins/ecosystem-panel/snapshot"

    # Just under the 3 MiB cap. A smaller body lands close to the heap limit,
    # which is only checked when the decoding process collects garbage, so it is
    # sometimes decoded and answered with 401.
    dense =
      IO.iodata_to_binary(["[", Enum.intersperse(List.duplicate(~s({"a":1}), 390_000), ","), "]"])

    assert byte_size(dense) < 3 * 1024 * 1024

    assert %{"error" => %{"code" => "payload_too_large"} = memory} =
             conn |> post_json(path, dense) |> json_response(413)

    assert memory["message"] =~ "memory"
    refute inspect(memory) =~ "MB"

    long = ~s({"a":") <> String.duplicate("x", 3 * 1024 * 1024) <> ~s("})

    assert %{"error" => %{"code" => "payload_too_large"} = size} =
             conn |> post_json(path, long) |> json_response(413)

    assert size["message"] =~ "exceeds the maximum allowed size"
  end

  test "the limit follows the body cap of the route, between Plug's default and 75 million words" do
    words = fn path -> Endpoint.json_heap_words(Plug.Test.conn(:post, path)) end

    for path <- @data_paths, do: assert(words.(path) == 75_000_000, path)
    assert words.("/v1/schemas/production") == 75_000_000
    assert words.("/v1/plugins/ecosystem-panel/snapshot") == 7_864_320
    assert words.("/v1/plugins/forms/w/a/p/b/d/c/sites/s/submissions") == 4_000_000
    assert words.("/v1/tickets") == 4_000_000
    assert words.("/v1/tickets/some-id/attachments") == 4_000_000
  end

  test "the render route has room to decode dense docs up to its 2 MiB cap" do
    conn = Plug.Test.conn(:post, "/v1/plugins/bulldocs/render")
    assert Endpoint.json_heap_words(conn) == 10 * Endpoint.render_body_length()
  end
end
