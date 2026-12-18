defmodule BarkparkWeb.PublishReviewTestHelpers do
  @moduledoc "Explicit second press and signed approvals for publish contract tests."
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint BarkparkWeb.Endpoint

  def confirm(view), do: view |> element("#approve-publication") |> render_click()

  def publish(view, event \\ "publish") do
    html = BarkparkWeb.EditorPost.press(view, event)
    if has_element?(view, "#approve-publication"), do: confirm(view), else: html
  end

  def bulk(view) do
    render_click(view, "bulk-publish", %{})
    confirm(view)
  end

  def publish_on(view, control) do
    html = BarkparkWeb.EditorPost.press_on(view, control)
    if has_element?(view, "#approve-publication"), do: confirm(view), else: html
  end

  def publish_document(id, type, dataset, opts) do
    opts = if opts[:caller_context], do: approved_opts(id, type, dataset, opts), else: opts
    Barkpark.Content.publish_document(id, type, dataset, opts)
  end

  def approved_opts(id, type, dataset, opts) do
    {:ok, %{review: token}} = Barkpark.Content.PublishApproval.review(id, type, dataset, opts)
    Keyword.put(opts, :publish_approval, %{"confirm" => true, "review" => token})
  end

  def approve_token(raw, dataset, id, type) do
    conn =
      BarkparkWeb.ConnCase.scoped_conn()
      |> Plug.Conn.put_req_header("authorization", "Bearer " <> raw)

    approve(conn, "/v1/data/mutate/#{dataset}", %{"id" => id, "type" => type})
  end

  def approve(conn, path, op, create \\ nil) do
    path =
      path
      |> String.split("?")
      |> hd()
      |> String.replace(~r{/v[^/]+/data/(mutate|actions)/}, "/v1/data/publish-review/")

    conn =
      conn
      |> Plug.Conn.delete_req_header("idempotency-key")
      |> Plug.Conn.put_req_header("content-type", "application/json")

    request = Map.take(op, ["id", "type"])
    request = if create, do: Map.put(request, "create", create), else: request
    response = post(conn, path, Jason.encode!(request))
    %{"review" => token} = json_response(response, 200)
    Map.put(op, "publishApproval", %{"confirm" => true, "review" => token})
  end

  def reviewed_post(conn, path, body) do
    payload =
      if is_binary(body), do: Jason.decode!(body), else: Jason.decode!(Jason.encode!(body))

    creates =
      for %{"create" => %{"_id" => id} = attrs} <- payload["mutations"] || [],
          into: %{},
          do: {id, attrs}

    operations =
      Enum.map(payload["mutations"] || [], fn
        %{"publish" => %{} = op} ->
          %{"publish" => approve(conn, path, op, creates[op["id"]])}

        other ->
          other
      end)

    if operations == (payload["mutations"] || []) do
      post(conn, path, body)
    else
      reviewed = Map.put(payload, "mutations", operations)
      post(conn, path, if(is_binary(body), do: Jason.encode!(reviewed), else: reviewed))
    end
  end
end
