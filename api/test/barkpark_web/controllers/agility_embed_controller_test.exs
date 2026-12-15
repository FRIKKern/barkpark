defmodule BarkparkWeb.AgilityEmbedControllerTest do
  use BarkparkWeb.ConnCase, async: false

  alias BarkparkWeb.StaticAssets

  @script "customElements.define('bp-agility', class extends HTMLElement {});"
  @style "bp-agility { display: block; }"
  @sha "aabbccdd11223344aabbccdd11223344aabbccdd"
  @path "/v1/embed/agility"

  setup do
    previous = Application.fetch_env(:barkpark, :agility_source)
    Application.put_env(:barkpark, :agility_source, nil)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:barkpark, :agility_source, value)
        :error -> Application.delete_env(:barkpark, :agility_source)
      end
    end)

    name = "agility-test-#{Ecto.UUID.generate()}"
    script = name <> ".js"
    style = name <> ".css"

    for {file, bytes} <- [{script, @script}, {style, @style}] do
      File.write!(StaticAssets.file(file), bytes)

      on_exit(fn ->
        File.rm!(StaticAssets.file(file))
        :persistent_term.erase({StaticAssets, file})
      end)
    end

    manifest = %{
      "script" => script,
      "styles" => [style],
      "integrity" => "sha384-" <> Base.encode64(:crypto.hash(:sha384, @script)),
      "contracts" => ["0.1", "0.2"],
      "sha" => @sha,
      "source" => "private build metadata"
    }

    %{manifest: manifest}
  end

  test "an anonymous host gets only verified, immutable assets and supported contracts", %{
    conn: conn,
    manifest: manifest
  } do
    put_manifest(manifest)
    conn = get(conn, @path)
    assert_headers(conn)
    body = json_response(conn, 200)

    assert body == %{
             "script" => StaticAssets.path(manifest["script"]),
             "styles" => Enum.map(manifest["styles"], &StaticAssets.path/1),
             "integrity" => manifest["integrity"],
             "contracts" => ["0.1", "0.2"],
             "sha" => @sha
           }

    for {url, bytes} <- [{body["script"], @script}, {hd(body["styles"]), @style}] do
      served = get(build_conn(), url)
      assert response(served, 200) == bytes
      assert get_resp_header(served, "cache-control") == ["public, max-age=31536000, immutable"]
    end
  end

  test "an external host can verify the advertised script and load its styles", %{
    conn: conn,
    manifest: manifest
  } do
    put_manifest(manifest)
    body = conn |> get(@path) |> json_response(200)
    external = put_req_header(build_conn(), "origin", "https://external.example")

    script = get(external, body["script"])
    bytes = response(script, 200)
    assert get_resp_header(script, "access-control-allow-origin") == ["*"]
    assert get_resp_header(script, "access-control-allow-credentials") == []
    assert body["integrity"] == "sha384-" <> Base.encode64(:crypto.hash(:sha384, bytes))

    [etag] = get_resp_header(script, "etag")
    cached = external |> put_req_header("if-none-match", etag) |> get(body["script"])
    assert cached.status == 304
    assert get_resp_header(cached, "access-control-allow-origin") == ["*"]

    for url <- body["styles"] do
      style = get(external, url)
      assert response(style, 200) == @style
      assert get_resp_header(style, "access-control-allow-origin") == ["*"]
    end
  end

  test "only current versioned Agility assets opt into CORS", %{manifest: manifest} do
    put_manifest(manifest)
    external = put_req_header(build_conn(), "origin", "https://external.example")
    script = manifest["script"]

    for url <- [StaticAssets.path("phoenix.js"), "/assets/#{script}", "/assets/v/old/#{script}"] do
      served = get(external, url)
      assert served.status == 200
      assert get_resp_header(served, "access-control-allow-origin") == [], url
    end

    File.write!(StaticAssets.file(script), "changed after pinning")
    changed = get(external, StaticAssets.path(script))
    assert changed.status == 200
    assert get_resp_header(changed, "access-control-allow-origin") == []
  end

  test "a missing or malformed pin does not affect Canvas" do
    assert_unavailable()
    Application.put_env(:barkpark, :agility_source, "{broken")
    assert_unavailable()

    canvas = get(build_conn(), "/v1/embed/canvas")
    assert_headers(canvas)

    assert json_response(canvas, 200) == %{
             "script" => StaticAssets.path("bp-paper-editor.bundle.js"),
             "styles" =>
               Enum.map(
                 ~w(bp-paper-editor.css bp-paper-editor-shell.css bp-paper-surface.css),
                 &StaticAssets.path/1
               )
           }
  end

  test "missing, malformed, unsupported or mismatched SRI never yields a script", %{
    manifest: manifest
  } do
    for integrity <- [
          nil,
          "",
          42,
          "sha384-not-a-digest",
          "md5-abc",
          "sha384-" <> Base.encode64(<<0::384>>)
        ] do
      put_manifest(Map.put(manifest, "integrity", integrity))
      assert_unavailable()
    end

    put_manifest(Map.delete(manifest, "integrity"))
    assert_unavailable()
    put_manifest(manifest)
    File.write!(StaticAssets.file(manifest["script"]), "changed after pinning")
    assert_unavailable()
  end

  test "an empty script fails even when its SHA-384 matches", %{manifest: manifest} do
    File.write!(StaticAssets.file(manifest["script"]), "")

    put_manifest(
      Map.put(manifest, "integrity", "sha384-" <> Base.encode64(:crypto.hash(:sha384, "")))
    )

    assert_unavailable()
  end

  test "rejects malformed metadata, missing files and drops of contract 0.1", %{
    manifest: manifest
  } do
    for patch <- [
          %{"script" => "https://example.org/bundle.js"},
          %{"script" => "../bundle.js"},
          %{"script" => "missing-agility.js"},
          %{"styles" => ["missing-agility.css"]},
          %{"styles" => [nil]},
          %{"styles" => "style.css"},
          %{"contracts" => ["0.2"]},
          %{"contracts" => ["0.1", nil]},
          %{"sha" => "not a commit"}
        ] do
      put_manifest(Map.merge(manifest, patch))
      assert_unavailable()
    end
  end

  defp put_manifest(manifest) do
    Application.put_env(:barkpark, :agility_source, Jason.encode!(manifest))
  end

  defp assert_unavailable do
    conn = get(build_conn(), @path)
    assert_headers(conn)
    body = json_response(conn, 503)
    assert Map.keys(body) == ["error"]

    assert %{"code" => "storage_unavailable", "message" => message, "request_id" => id} =
             body["error"]

    assert message =~ "Agility"
    assert [id] == get_resp_header(conn, "x-request-id")
  end

  defp assert_headers(conn) do
    assert get_resp_header(conn, "cache-control") == ["no-cache"]
    assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
    assert get_resp_header(conn, "referrer-policy") == ["strict-origin-when-cross-origin"]
  end
end
