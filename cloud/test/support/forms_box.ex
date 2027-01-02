defmodule BarkparkCloud.FormsBox do
  @moduledoc """
  A box that holds `form_endpoint` documents and keeps the publish rule
  (`docs/contracts/publish-approval.md`), for tests of `Sites.Forms`.

  A stored draft is published only with the review of exactly that draft over
  exactly that published version. The one exception is a request of a `create`
  and a `publish` alone, for a document that has no version yet. A refused
  request stores nothing. `review: false` is a box from before the rule.
  `review_refusal: 403` is a box that saves drafts but gives no review.
  `lost_answer: 2` is a box that does the second write, but whose answer to it
  never comes; `{2, 502}` is one where a proxy answers 502 in its place.
  """

  @doc """
  Starts a box and programs `StudioLinkFakeHttpClient` with it. `:live` and
  `:drafts` are `%{id => content}`. `:race` runs once, on the state, right
  before the given write: `{2, fun}`.
  """
  def start(opts \\ []) do
    state = %{
      review: Keyword.get(opts, :review, true),
      review_refusal: opts[:review_refusal],
      live: stored(opts[:live] || %{}),
      drafts: stored(opts[:drafts] || %{}),
      race: opts[:race],
      lost_answer: opts[:lost_answer],
      read_fault_after_publish: opts[:read_fault_after_publish] || false,
      published?: false,
      requests: []
    }

    {:ok, box} = Agent.start_link(fn -> state end)

    data = "/w/acme/p/blog/v1/data"
    plugins = %{status: 200, body: ~s({"plugins":[{"name":"forms"}]})}
    inbox = %{status: 200, body: ~s({"result":{"documents":[],"hasMore":false}})}
    ids = Map.keys(state.live) ++ Map.keys(state.drafts) ++ (opts[:ids] || [])

    ids
    |> Map.new(&{"#{data}/doc/production/form_endpoint/#{&1}", fn r -> read(box, &1, r) end})
    |> Map.merge(%{
      "/v1/plugins" => {:ok, plugins},
      "#{data}/query/production/form_submission" => {:ok, inbox},
      "#{data}/mutate/production" => fn r -> mutate(box, Jason.decode!(r.body)) end,
      "#{data}/publish-review/production" => fn r -> review(box, Jason.decode!(r.body)) end
    })
    |> BarkparkCloud.StudioLinkFakeHttpClient.program()

    box
  end

  @doc "The content readers and the form intake meet, or nil."
  def live(box, id), do: Agent.get(box, & &1.live[id][:content])
  @doc "The content of the stored draft, or nil."
  def draft(box, id), do: Agent.get(box, & &1.drafts[id][:content])
  @doc "The operations of every write sent, refused ones too."
  def writes(box), do: Agent.get(box, &Enum.reverse(&1.requests))

  @doc "What somebody else does meanwhile."
  def put(box, where, id, content), do: Agent.update(box, &put_in(&1, [where, id], doc(content)))

  defp stored(docs), do: Map.new(docs, fn {id, content} -> {id, doc(content)} end)

  defp doc(content),
    do: %{title: "T", content: content, rev: "r#{System.unique_integer([:positive])}"}

  defp read(box, id, req) do
    s = Agent.get(box, & &1)
    query = URI.decode_query(URI.parse(req.url).query || "")

    found =
      case query["perspective"] do
        "raw" -> tag(s.live[id], false) || tag(s.drafts[id], true)
        "drafts" -> tag(s.drafts[id], true) || tag(s.live[id], false)
        "published" -> tag(s.live[id], false)
      end

    cond do
      s.read_fault_after_publish and s.published? -> {:error, :timeout}
      found -> answer(200, %{"result" => render(id, found)})
      true -> refuse(404, "not_found")
    end
  end

  defp tag(nil, _), do: nil
  defp tag(doc, draft?), do: {doc, draft?}

  defp render(id, {doc, draft?}) do
    Map.merge(doc.content, %{
      "_id" => if(draft?, do: "drafts." <> id, else: id),
      "_type" => "form_endpoint",
      "_rev" => doc.rev,
      "_draft" => draft?,
      "title" => doc.title
    })
  end

  defp review(box, %{"id" => id}) do
    s = Agent.get(box, & &1)

    case s.drafts[id] do
      nil ->
        refuse(404, "not_found")

      _ when is_integer(s.review_refusal) ->
        refuse(s.review_refusal, "forbidden")

      draft ->
        answer(200, %{
          "draftRevision" => draft.rev,
          "publishedRevision" => s.live[id][:rev],
          "before" => shown(s.live[id]),
          "result" => shown(draft),
          "review" => sign(s, id)
        })
    end
  end

  defp shown(nil), do: nil
  defp shown(doc), do: %{"title" => doc.title, "content" => doc.content}

  defp sign(s, id) do
    {id, s.drafts[id][:rev], s.live[id][:rev]}
    |> :erlang.term_to_binary()
    |> Base.url_encode64()
  end

  defp mutate(box, %{"mutations" => ops}) do
    Agent.get_and_update(box, fn s ->
      s = race(s)
      s = %{s | requests: [Enum.flat_map(ops, &Map.keys/1) | s.requests]}
      birth? = match?([%{"create" => _}, %{"publish" => _}], ops)

      Enum.reduce_while(ops, {s, []}, fn op, {now, results} ->
        case apply_op(op, now, birth?) do
          {:ok, now, result} -> {:cont, {now, [result | results]}}
          {:refuse, status, code} -> {:halt, {:refuse, status, code}}
        end
      end)
      |> case do
        {:refuse, status, code} -> {refuse(status, code), s}
        {now, results} -> {written(now, Enum.reverse(results)), now}
      end
    end)
  end

  defp written(s, results) do
    write = length(s.requests)

    case s.lost_answer do
      ^write -> {:error, :timeout}
      {^write, status} -> refuse(status, "bad_gateway")
      _ -> answer(200, %{"results" => results})
    end
  end

  defp race(%{race: {write, fun}} = s) when length(s.requests) + 1 == write,
    do: %{fun.(s) | race: nil}

  defp race(s), do: s

  defp apply_op(%{"create" => %{"_id" => id} = attrs}, s, _birth?) do
    if s.drafts[id], do: {:refuse, 409, "conflict"}, else: save(s, id, attrs)
  end

  defp apply_op(%{"createOrReplace" => %{"_id" => id} = attrs}, s, _birth?),
    do: save(s, id, attrs)

  defp apply_op(%{"publish" => %{"id" => id} = op}, s, birth?) do
    approval = op["publishApproval"]

    cond do
      is_nil(s.drafts[id]) ->
        {:refuse, 404, "not_found"}

      approval && not (approval["confirm"] == true and approval["review"] == sign(s, id)) ->
        {:refuse, 409, "publish_review_stale"}

      is_nil(approval) and s.review and not (birth? and is_nil(s.live[id])) ->
        {:refuse, 428, "publish_approval_required"}

      true ->
        {draft, drafts} = Map.pop!(s.drafts, id)
        now = %{s | drafts: drafts, live: Map.put(s.live, id, draft), published?: true}
        {:ok, now, %{"operation" => "publish", "document" => render(id, {draft, false})}}
    end
  end

  defp apply_op(%{"deleteExactDraft" => %{"id" => "drafts." <> id, "ifRevisionID" => rev}}, s, _) do
    case s.drafts[id] do
      nil -> {:refuse, 404, "not_found"}
      %{rev: ^rev} -> {:ok, %{s | drafts: Map.delete(s.drafts, id)}, %{"operation" => "delete"}}
      _ -> {:refuse, 412, "precondition_failed"}
    end
  end

  defp apply_op(_, _, _), do: {:refuse, 400, "malformed"}

  defp save(s, id, attrs) do
    draft = %{doc(attrs["content"]) | title: attrs["title"]}
    now = put_in(s, [:drafts, id], draft)
    {:ok, now, %{"operation" => "create", "document" => render(id, {draft, true})}}
  end

  defp answer(status, body), do: {:ok, %{status: status, body: Jason.encode!(body)}}
  defp refuse(status, code), do: answer(status, %{"error" => %{"code" => code}})
end
