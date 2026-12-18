defmodule BarkparkWeb.SanityCompat.NextBlogLiveLoopTest do
  use BarkparkWeb.ConnCase, async: false

  alias BarkparkWeb.SanitySiteFixture

  @post_query ~s|*[_type == "post" && slug.current == $slug][0]{_id, title}|
  @settings_query ~s|*[_type == "settings"][0]{title}|
  @draft_id "drafts.post-hello"

  test "a draft edit revalidates the post fetch and a reconnect replays a missed edit" do
    site = SanitySiteFixture.seed!()
    post_params = %{"$slug" => Jason.encode!("hello-world")}

    assert %{
             "result" => %{"_id" => "post-hello", "title" => "Hello world (draft edit)"},
             "syncTags" => post_tags
           } = fetch(site, @post_query, post_params)

    assert %{"result" => %{"title" => "Barkpark Blog"}, "syncTags" => settings_tags} =
             fetch(site, @settings_query)

    assert Enum.any?(settings_tags, &String.starts_with?(&1, "s1:"))

    title = "Hello from the live stream"

    assert [
             %{"event" => "welcome", "data" => %{}},
             %{"event" => "message", "id" => event_id, "data" => %{"tags" => tags}}
           ] = stream(site, [], fn -> patch_title(site, title) end)

    fetches = %{"post" => post_tags, "settings" => settings_tags}
    assert matching_fetches(tags, fetches) == ["post"]

    assert %{"result" => %{"_id" => "post-hello", "title" => ^title}} =
             fetch(site, @post_query, Map.put(post_params, "lastLiveEventId", event_id))

    patch_title(site, "Hello after reconnect")

    assert [
             %{"event" => "welcome", "id" => resume_id},
             %{"event" => "message", "id" => resume_id, "data" => %{"tags" => replayed_tags}}
           ] = stream(site, [{"last-event-id", event_id}], fn -> :ok end)

    assert resume_id != event_id
    assert matching_fetches(replayed_tags, fetches) == ["post"]
  end

  # #23091: the published page of a token-held stream without includeDrafts.
  # A draft edit sends nothing; publishing it (the Actions API, as Studio and
  # `client.action()` publish) sends the published fetch's tag and not another
  # page's, and the refetch shows the published title.
  test "a publish through the Actions API revalidates the published post fetch" do
    site = SanitySiteFixture.seed!()
    post_params = %{"$slug" => Jason.encode!("hello-world")}

    assert %{"result" => %{"title" => "Hello world"}, "syncTags" => post_tags} =
             fetch(site, @post_query, post_params, "published")

    assert %{"syncTags" => settings_tags} = fetch(site, @settings_query, %{}, "published")

    assert [%{"event" => "welcome"}] =
             stream(site, [], fn -> patch_title(site, "Edited, not published") end, false)

    assert [%{"event" => "welcome"}, %{"event" => "message", "data" => %{"tags" => tags}}] =
             stream(site, [], fn -> publish(site) end, false)

    fetches = %{"post" => post_tags, "settings" => settings_tags}
    assert matching_fetches(tags, fetches) == ["post"]

    assert %{"result" => %{"title" => "Edited, not published"}} =
             fetch(site, @post_query, post_params, "published")
  end

  defp matching_fetches(tags, fetches) do
    assert tags != []
    assert Enum.all?(tags, &String.starts_with?(&1, "s1:"))

    for {fetch, sync_tags} <- fetches, Enum.any?(tags, &(&1 in sync_tags)), do: fetch
  end

  defp data_path(site, action),
    do: "/w/#{site.workspace}/p/#{site.project}/v2025-02-19/data/#{action}/#{site.dataset}"

  defp fetch(site, query, params \\ %{}, perspective \\ "drafts") do
    options = %{
      "query" => query,
      "returnQuery" => "false",
      "perspective" => perspective,
      "tag" => "next-loader.fetch"
    }

    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> site.token)
    |> get(
      data_path(site, "query") <> "?" <> URI.encode_query(Map.merge(options, params), :rfc3986)
    )
    |> json_response(200)
  end

  defp patch_title(site, title) do
    patch = %{"id" => @draft_id, "set" => %{"title" => title}}
    body = Jason.encode!(%{"mutations" => [%{"patch" => patch}]})

    assert %{"results" => [%{"id" => @draft_id}]} =
             scoped_conn()
             |> put_req_header("authorization", "Bearer " <> site.write_token)
             |> put_req_header("content-type", "application/json")
             |> post(data_path(site, "mutate") <> "?returnIds=true&visibility=sync", body)
             |> json_response(200)
  end

  defp publish(site) do
    conn = scoped_conn() |> put_req_header("authorization", "Bearer " <> site.write_token)

    op =
      BarkparkWeb.PublishReviewTestHelpers.approve(conn, data_path(site, "actions"), %{
        "id" => "post-hello",
        "type" => "post"
      })

    action = %{
      "publishApproval" => op["publishApproval"],
      "actionType" => "sanity.action.document.publish",
      "draftId" => @draft_id,
      "publishedId" => "post-hello"
    }

    assert %{"transactionId" => _} =
             scoped_conn()
             |> put_req_header("authorization", "Bearer " <> site.write_token)
             |> put_req_header("content-type", "application/json")
             |> post(data_path(site, "actions"), Jason.encode!(%{"actions" => [action]}))
             |> json_response(200)
  end

  defp stream(site, headers, during, drafts? \\ true) do
    test_pid = self()
    ref = make_ref()

    conn =
      scoped_conn()
      |> put_req_header("authorization", "Bearer " <> site.token)
      |> put_req_header("accept", "text/event-stream")
      |> merge_req_headers(headers)
      |> register_before_send(fn conn ->
        send(test_pid, {ref, conn.status, get_resp_header(conn, "content-type")})
        conn
      end)

    task =
      Task.async(fn ->
        get(
          conn,
          data_path(site, "live/events") <> if(drafts?, do: "?includeDrafts=true", else: "")
        )
      end)

    # The endpoint subscribes before sending headers. The sync write delivers
    # its PubSub event before returning, so :flush can run the batch immediately.
    assert_receive {^ref, status, content_type}, 5_000
    assert status == 200
    assert ["text/event-stream" <> _] = content_type
    during.()
    send(task.pid, :flush)
    send(task.pid, :retire)

    task |> Task.await(5_000) |> Map.fetch!(:resp_body) |> frames()
  end

  defp frames(body) do
    for block <- String.split(body, "\n\n", trim: true),
        not String.starts_with?(block, [":", "event: retire\n"]) do
      block
      |> String.split("\n")
      |> Map.new(fn line ->
        [field, value] = String.split(line, ": ", parts: 2)
        {field, value}
      end)
      |> Map.update!("data", &Jason.decode!/1)
    end
  end
end
