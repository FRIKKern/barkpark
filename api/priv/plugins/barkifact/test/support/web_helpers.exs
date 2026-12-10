defmodule Barkpark.Plugins.Barkifact.WebHelpers do
  @moduledoc false
  # Shared setup for the sandbox frame and shell tests: a workspace with
  # Barkifact on, a signed-in owner, and requests on either host.

  import Phoenix.ConnTest
  import Plug.Conn

  alias Barkpark.{Accounts, Tenancy}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  import Barkpark.TenancyFixtures, only: [create_workspace!: 0, create_project!: 1]

  @endpoint BarkparkWeb.Endpoint

  def page_setup(_context \\ %{}) do
    dir = Path.join(System.tmp_dir!(), "barkifact-web-" <> Ecto.UUID.generate())
    prior = Application.get_env(:barkpark, :media_upload_dir)
    Application.put_env(:barkpark, :media_upload_dir, dir)

    ExUnit.Callbacks.on_exit(fn ->
      Application.put_env(:barkpark, :media_upload_dir, prior)
      File.rm_rf(dir)
    end)

    workspace = create_workspace!()
    project = create_project!(workspace)
    {:ok, dataset} = Tenancy.create_dataset(project, %{slug: "production", name: "Production"})
    set_enabled!(workspace, true)
    {owner, session} = member!(workspace, "member")

    %{
      workspace: workspace,
      project: project,
      dataset: dataset,
      owner: owner,
      session: session,
      root: "/w/#{workspace.slug}/p/#{project.slug}/v1/barkifacts"
    }
  end

  def set_enabled!(workspace, enabled) do
    {:ok, _} =
      Tenancy.set_workspace_plugin_settings(workspace.id, %{
        "barkifact" => %{"enabled" => enabled}
      })
  end

  def member!(workspace, role) do
    user =
      Barkpark.AccountsFixtures.register_user("barkifact-#{Ecto.UUID.generate()}@example.com")

    {:ok, _} = TenancyAuth.create_membership(workspace.id, user.id, role, "user")
    {:ok, raw} = Accounts.create_user_session_token(user)
    {user, raw}
  end

  def api(method, path, session, body \\ %{}) do
    conn =
      build_conn()
      |> put_req_header("accept", "application/json")
      |> put_req_header("x-requested-with", "bp-studio")
      |> init_test_session(%{"user_session" => session})

    if method in [:post, :put] do
      conn
      |> put_req_header("content-type", "application/json")
      |> dispatch(@endpoint, method, path, Jason.encode!(body))
    else
      dispatch(conn, @endpoint, method, path)
    end
    |> tap(fn conn -> conn.status in 200..299 || raise "#{method} #{path}: #{conn.resp_body}" end)
    |> then(&Jason.decode!(&1.resp_body))
  end

  def publish(ctx, body, session \\ nil) do
    body = if body["entry"] =~ "<title", do: body, else: Map.put_new(body, "title", "Page")
    api(:post, ctx.root, session || ctx.session, body)
  end

  def update(ctx, receipt, body, session \\ nil) do
    api(
      :put,
      ctx.root <> "/" <> receipt["id"],
      session || ctx.session,
      Map.put(body, "ifRev", receipt["rev"])
    )
  end

  def confirm_delete(ctx, receipt, session \\ nil) do
    confirm_delete(ctx, receipt, session, %{"confirmation" => receipt["title"]})
  end

  def confirm_delete(ctx, receipt, session, confirmation) do
    session = session || elem(member!(ctx.workspace, "admin"), 1)

    path =
      Barkpark.Plugins.Barkifact.DeleteConfirmation.url(
        ctx.workspace,
        ctx.project,
        ctx.dataset,
        receipt["id"]
      )

    url = URI.parse(path)
    path = url.path <> "?" <> url.query

    conn =
      build_conn()
      |> init_test_session(%{"user_session" => session})
      |> get(path)

    [_, token] = Regex.run(~r/name="_csrf_token" value="([^"]+)"/, html_response(conn, 200))

    build_conn()
    |> put_private(:plug_skip_csrf_protection, false)
    |> init_test_session(%{
      "user_session" => session,
      "_csrf_token" => get_session(conn, "_csrf_token")
    })
    |> post(path, Map.merge(confirmation, %{"_csrf_token" => token, "ifRev" => receipt["rev"]}))
  end

  def read_file_response(conn) do
    response = Phoenix.ConnTest.json_response(conn, 200)
    %{"untrusted" => true, "notice" => _notice} = response
    Map.drop(response, ["untrusted", "notice"])
  end

  def text_file(path, text, type \\ "text/plain"),
    do: %{"path" => path, "contentType" => type, "size" => byte_size(text), "text" => text}

  def binary_file(path, bytes, type),
    do: %{
      "path" => path,
      "contentType" => type,
      "size" => byte_size(bytes),
      "base64" => Base.encode64(bytes)
    }

  def page(ctx, receipt),
    do: %{workspace_id: ctx.workspace.id, dataset_id: ctx.dataset.id, doc_id: receipt["id"]}

  @doc "GET the shell `/a/:id` as `session` (nil: signed out)."
  def shell(id, session, query \\ "") do
    conn = build_conn() |> put_req_header("accept", "text/html")
    conn = if session, do: init_test_session(conn, %{"user_session" => session}), else: conn
    get(conn, "/a/" <> id <> query)
  end

  @doc "The iframe of a shell response: its attributes as a map."
  def iframe(conn) do
    [frame] =
      conn.resp_body |> LazyHTML.from_document() |> LazyHTML.query("iframe") |> Enum.to_list()

    frame |> LazyHTML.attributes() |> hd() |> Map.new()
  end

  @doc """
  Request a frame URL the way a browser in the shell's iframe would: an
  absolute URL goes to its host, a relative one to the Studio host.
  `headers` defaults to a framed navigation.
  """
  def frame_get(url, headers \\ [{"sec-fetch-dest", "iframe"}, {"sec-fetch-mode", "navigate"}]) do
    uri = URI.parse(url)
    conn = Enum.reduce(headers, build_conn(), fn {k, v}, c -> put_req_header(c, k, v) end)
    conn = if uri.host, do: %{conn | host: uri.host}, else: conn
    path = if uri.query, do: uri.path <> "?" <> uri.query, else: uri.path
    dispatch(conn, @endpoint, :get, path)
  end

  @doc "A sibling file of a frame URL (same token, another path)."
  def sibling(url, path), do: url |> String.replace(~r{/index\.html\z}, "/" <> path)

  @doc "Turns the sandbox host family off for one test (the opaque-origin fallback)."
  def without_sandbox_host do
    prior = Application.fetch_env(:barkpark, :sandbox_host)
    Application.put_env(:barkpark, :sandbox_host, false)

    ExUnit.Callbacks.on_exit(fn ->
      case prior do
        {:ok, value} -> Application.put_env(:barkpark, :sandbox_host, value)
        :error -> Application.delete_env(:barkpark, :sandbox_host)
      end
    end)
  end

  @doc "Turns the opaque-origin fallback off for one test (it is on in test config)."
  def without_opaque_fallback do
    prior = Application.fetch_env(:barkpark, :barkifact_opaque_fallback)
    Application.put_env(:barkpark, :barkifact_opaque_fallback, false)

    ExUnit.Callbacks.on_exit(fn ->
      case prior do
        {:ok, value} -> Application.put_env(:barkpark, :barkifact_opaque_fallback, value)
        :error -> Application.delete_env(:barkpark, :barkifact_opaque_fallback)
      end
    end)
  end

  @doc "A frame URL whose token was signed `age` seconds ago (an expired link)."
  def aged_url(url, ctx, receipt, age) do
    mode = if String.starts_with?(url, "/"), do: "opaque", else: "host"

    claims = %{
      "w" => ctx.workspace.id,
      "d" => ctx.dataset.id,
      "i" => receipt["id"],
      "r" => receipt["rev"],
      "m" => mode
    }

    token =
      Phoenix.Token.sign(@endpoint, "barkifact frame v1", claims,
        signed_at: System.system_time(:second) - age
      )

    Regex.replace(~r{/(t|frame)/[^/]+/}, url, "/\\1/#{token}/")
  end

  def csp_directives(conn) do
    [csp] = get_resp_header(conn, "content-security-policy")

    csp
    |> String.split(";")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end
end
