defmodule BarkparkWeb.BulldocsRenderTest do
  @moduledoc """
  R4.4a (task-c6ebe6038ad7afb4): `POST /v1/plugins/bulldocs/render` hands back
  the paper reader's HTML for a doc in the body and stores nothing.

    * a golden doc renders byte-equal to the pd-parity goldens' `expectedHtml`
      (what `/papers/:slug` renders per block), and no table gains or loses a
      row;
    * a broken doc, an oversized body, oversized HTML and an unauthenticated
      call each get a 4xx with a reason — never HTML, never a 500;
    * no request issues a write statement.
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.PortableDoc.LimitDocs
  import ExUnit.CaptureLog

  alias Barkpark.{Auth, Repo, TenancyFixtures}
  alias Barkpark.PortableDoc.Validate
  alias BarkparkWeb.{BulldocsIngestController, Endpoint}

  @path "/v1/plugins/bulldocs/render"
  @dataset "production"
  @goldens "test/support/fixtures/pd-parity"

  defp doc(blocks), do: %{"blocks" => blocks, "packs" => Barkpark.PortableDoc.Spec.Packs.names()}

  defp goldens do
    @goldens
    |> File.ls!()
    |> Enum.filter(&String.ends_with?(&1, ".golden.json"))
    |> Enum.reject(&(&1 == "pre-gate-badge.golden.json"))
    |> Enum.sort()
    |> Enum.map(&(@goldens |> Path.join(&1) |> File.read!() |> Jason.decode!()))
  end

  defp golden(name) do
    @goldens
    |> Path.join("#{name}.golden.json")
    |> File.read!()
    |> Jason.decode!()
    |> Map.get("input")
  end

  defp golden_blocks do
    goldens()
    |> Enum.with_index()
    |> Enum.map(fn {g, i} -> Map.put(g["input"], "id", "golden-#{i}") end)
  end

  defp token! do
    ws = TenancyFixtures.create_workspace!()
    TenancyFixtures.create_project!(ws, "default")
    raw = "render-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(raw, "render admin", @dataset, ["admin"], ws.id)
    raw
  end

  defp read_token! do
    raw = "render-read-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(raw, "render reader", @dataset, ["read"])
    raw
  end

  defp post_render(body, token) do
    conn = put_req_header(scoped_conn(), "content-type", "application/json")
    conn = if token, do: put_req_header(conn, "authorization", "Bearer " <> token), else: conn
    post(conn, @path, body)
  end

  defp post_each(bodies) do
    bodies
    |> Enum.chunk_every(50)
    |> Enum.flat_map(fn chunk ->
      token = token!()
      Enum.map(chunk, &post_render(Jason.encode!(&1), token))
    end)
  end

  defp error(resp), do: Jason.decode!(resp.resp_body)["error"]

  defp put_at(m, [k], v) when is_map(m), do: Map.put(m, k, v)
  defp put_at(l, [i], v) when is_list(l), do: List.replace_at(l, i, v)
  defp put_at(m, [k | rest], v) when is_map(m), do: Map.update!(m, k, &put_at(&1, rest, v))
  defp put_at(l, [i | rest], v) when is_list(l), do: List.update_at(l, i, &put_at(&1, rest, v))

  defp capture_sql(fun) do
    me = self()
    id = "render-sql-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      id,
      [:barkpark, :repo, :query],
      fn _event, _measure, meta, _ -> if self() == me, do: send(me, {:sql, meta.query}) end,
      nil
    )

    try do
      fun.()
    after
      :telemetry.detach(id)
    end

    collect_sql([])
  end

  defp collect_sql(acc) do
    receive do
      {:sql, query} -> collect_sql([query | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp paragraphs_body(cap) do
    block = fn i ->
      %{
        "id" => "p" <> String.pad_leading("#{i}", 7, "0"),
        "type" => "paragraph",
        "content" => [%{"type" => "text", "value" => String.duplicate("word ", 70)}]
      }
    end

    size = byte_size(Jason.encode!(block.(0)))
    count = div(cap - byte_size(~s({"blocks":[]})) + 1, size + 1)
    Jason.encode!(%{"blocks" => Enum.map(1..count, block)})
  end

  defp row_counts do
    %{rows: tables} =
      Repo.query!(
        "SELECT table_name FROM information_schema.tables " <>
          "WHERE table_schema = 'public' AND table_type = 'BASE TABLE' ORDER BY table_name"
      )

    Map.new(tables, fn [t] ->
      %{rows: [[n]]} = Repo.query!(~s[SELECT count(*) FROM "#{t}"])
      {t, n}
    end)
  end

  # `Barkpark.Pulse.Metrics` is node-global and writes its buffered cost to
  # `pulse_meters` once a minute. This module is sync, so its sandbox is shared
  # and that write lands in this test's transaction: when the minute fell inside
  # the window below, `pulse_meters` went 0 -> 1 with no write from the render
  # (main 9c6ff4756, run 48522418096). Suspend the sampler for the window, so a
  # row that appears is the render's. Its ticks queue and run on resume.
  defp hold_node_meter_flush! do
    case Process.whereis(Barkpark.Pulse.Metrics) do
      nil ->
        :ok

      pid ->
        :ok = :sys.suspend(pid)
        on_exit(fn -> if Process.alive?(pid), do: :sys.resume(pid) end)
    end
  end

  setup do
    TenancyFixtures.ensure_default_scope!()
    %{token: token!()}
  end

  test "render accepts a sheet only with the document declaration", %{token: token} do
    body = %{"blocks" => [golden("sheet")]}
    refused = post_render(Jason.encode!(body), token)
    assert refused.status == 422

    assert error(refused)["violations"] == [
             %{"code" => "unknown_block_type", "path" => "/blocks/0/type"}
           ]

    assert post_render(Jason.encode!(Map.put(body, "packs", ["sheets"])), token).status == 200
  end

  describe "a golden doc" do
    test "renders byte-equal to the reader's per-block golden HTML, joined", %{token: token} do
      goldens = goldens()
      assert length(goldens) == 79

      resp = post_render(Jason.encode!(doc(golden_blocks())), token)

      assert resp.status == 200, resp.resp_body

      assert Jason.decode!(resp.resp_body)["html"] ==
               Enum.map_join(goldens, "", & &1["expectedHtml"])
    end

    test "each golden alone renders its own expectedHtml" do
      resps = post_each(Enum.map(golden_blocks(), &doc([&1])))

      for {block, golden, resp} <- Enum.zip([golden_blocks(), goldens(), resps]) do
        assert resp.status == 200, "#{block["type"]}: #{resp.resp_body}"
        assert Jason.decode!(resp.resp_body)["html"] == golden["expectedHtml"], block["type"]
      end
    end

    test "writes nothing: no INSERT, UPDATE or DELETE runs, and every table keeps its row count",
         %{token: token} do
      bodies = [
        {Jason.encode!(doc(golden_blocks())), 200},
        {Jason.encode!(%{"blocks" => [%{"type" => "nope"}]}), 422},
        {Jason.encode!(doc([put_at(golden("field-select"), ["options", 0], true)])), 200}
      ]

      hold_node_meter_flush!()
      before = row_counts()
      assert map_size(before) > 20

      for {body, status} <- bodies do
        sql = capture_sql(fn -> assert post_render(body, token).status == status end)
        assert Enum.any?(sql, &(&1 =~ ~r/^\s*SELECT/i)), "no SQL was captured"
        assert Enum.reject(sql, &(&1 =~ ~r/^\s*SELECT/i)) == []
      end

      assert row_counts() == before
    end
  end

  describe "a broken doc" do
    test "gets 422 with every violation, and no HTML", %{token: token} do
      resp =
        post_render(
          Jason.encode!(%{
            "blocks" => [
              %{"type" => "nope"},
              %{"type" => "heading", "level" => "one", "text" => "x"}
            ]
          }),
          token
        )

      assert resp.status == 422
      body = Jason.decode!(resp.resp_body)
      refute Map.has_key?(body, "html")
      assert body["error"]["code"] == "validation_failed"
      assert body["error"]["message"] =~ "violation"

      assert %{"code" => "unknown_block_type", "path" => "/blocks/0/type"} in body["error"][
               "violations"
             ]

      assert Enum.any?(body["error"]["violations"], &(&1["path"] =~ "/blocks/1"))
    end

    test "with no blocks array gets 422 not_a_doc", %{token: token} do
      for body <- [
            %{},
            %{"blocks" => "x"},
            %{"blocks" => %{}},
            %{"blocks" => nil},
            [%{"type" => "divider"}]
          ] do
        resp = post_render(Jason.encode!(body), token)
        assert resp.status == 422
        assert error(resp)["violations"] == [%{"code" => "not_a_doc", "path" => "/blocks"}]
      end
    end

    test "a block at the depth cap gets 422 too_deep; one level less renders", %{token: token} do
      leaf = %{"type" => "paragraph", "content" => [%{"type" => "text", "value" => "deep"}]}

      nest = fn levels ->
        Enum.reduce(1..levels, leaf, fn i, inner ->
          %{"id" => "s#{i}", "type" => "section", "blocks" => [inner]}
        end)
      end

      at_cap = post_render(Jason.encode!(%{"blocks" => [nest.(Validate.max_depth())]}), token)
      assert at_cap.status == 422

      assert error(at_cap)["violations"] == [
               %{
                 "code" => "too_deep",
                 "path" => "/blocks/0" <> String.duplicate("/blocks/0", Validate.max_depth())
               }
             ]

      under = post_render(Jason.encode!(%{"blocks" => [nest.(Validate.max_depth() - 1)]}), token)
      assert under.status == 200, under.resp_body
      assert Jason.decode!(under.resp_body)["html"] =~ "deep"
    end

    test "an inline link with boolean children gets 422 wrong_field_type", %{token: token} do
      block = put_at(golden("paragraph"), ["content", 5, "children"], true)
      resp = post_render(Jason.encode!(%{"blocks" => [block]}), token)

      assert resp.status == 422

      assert error(resp)["violations"] == [
               %{"code" => "wrong_field_type", "path" => "/blocks/0/content/5/children"}
             ]
    end

    test "accepted nested values render without losing adjacent text", %{token: token} do
      shapes = [
        {"field-select", ["options", 0], true, ">Live<"},
        {"field-select", ["options", 1], 1, ">live<"},
        {"paragraph", ["content", 5, "children"], "A & B", ">A &amp; B</a>"},
        {"chat-question", ["questions", 0, "question"], [nil], ">Go<"},
        {"chat-question", ["questions", 0, "options", 0], %{}, "Which renderer is canonical?"},
        {"composite", ["fields", 1, "name"], %{"type" => "x"}, ">Field notes<"}
      ]

      for {type, path, value, expected} <- shapes do
        block = put_at(golden(type), path, value)
        resp = post_render(Jason.encode!(doc([block])), token)
        assert resp.status == 200, "#{type}: #{resp.resp_body}"
        assert Jason.decode!(resp.resp_body)["html"] =~ expected, type
      end
    end

    test "a renderer exception gets 422 unrenderable and logs the type and path without content" do
      body =
        doc([golden("divider"), put_at(golden("paragraph"), ["content", 0, "value"], "SENTINEL")])

      exceptions = [
        %BadMapError{term: "SENTINEL"},
        %ArgumentError{message: "SENTINEL"},
        %Protocol.UndefinedError{protocol: String.Chars, value: %{"text" => "SENTINEL"}}
      ]

      for exception <- exceptions do
        render = fn
          %{"type" => "divider"}, _ -> "<hr>"
          %{"type" => "paragraph"}, _ -> raise exception
        end

        log =
          capture_log(fn ->
            resp = BulldocsIngestController.render_doc(scoped_conn(), body, render)
            assert resp.status == 422

            assert error(resp)["violations"] == [
                     %{"code" => "unrenderable", "path" => "/blocks/1"}
                   ]

            refute resp.resp_body =~ "SENTINEL"
          end)

        assert log =~
                 "bulldocs render: /blocks/1 (paragraph) raised #{inspect(exception.__struct__)}"

        refute log =~ "SENTINEL"
      end
    end

    test "a field of every JSON type in every golden never gets a 500" do
      values = [nil, 1, "x", [], %{}, [1], [%{}]]

      variants =
        for block <- golden_blocks(),
            {key, _} <- block,
            key not in ["id", "type"],
            v <- values,
            do: Map.put(block, key, v)

      statuses =
        variants
        |> Enum.map(&doc([&1]))
        |> post_each()
        |> Enum.frequencies_by(& &1.status)

      assert Map.keys(statuses) -- [200, 422] == [], inspect(statuses)
      assert statuses[200] > 100 and statuses[422] > 100, inspect(statuses)
    end

    test "a body that is not JSON gets 400 malformed", %{token: token} do
      resp = post_render("{\"blocks\": [", token)
      assert resp.status == 400
      assert error(resp)["code"] == "malformed"
    end
  end

  describe "the door" do
    test "a real doc of exactly 2 MiB renders; one byte more gets 413 payload_too_large naming the cap",
         %{token: token} do
      cap = Endpoint.render_body_length()
      assert cap == 2 * 1024 * 1024
      body = paragraphs_body(cap)
      assert byte_size(body) > cap - 500 and byte_size(body) <= cap

      at_cap = post_render(body <> String.duplicate(" ", cap - byte_size(body)), token)
      assert at_cap.status == 200, String.slice(at_cap.resp_body, 0, 300)
      assert Jason.decode!(at_cap.resp_body)["html"] =~ "word word"

      over = post_render(body <> String.duplicate(" ", cap - byte_size(body) + 1), token)
      assert over.status == 413
      assert error(over)["code"] == "payload_too_large"
      assert error(over)["message"] =~ "2.0 MiB"
    end

    # With no token the answer after decoding is a 401. A list of empty objects
    # is the JSON that needs the most memory for its size.
    test "the densest body under the cap is decoded, not refused for the memory it takes" do
      cap = Endpoint.render_body_length()
      count = div(cap - 20, 3)
      body = ~s({"blocks":[{}) <> String.duplicate(",{}", count - 1) <> "]}"
      assert byte_size(body) > cap - 20 and byte_size(body) <= cap

      resp = post_render(body, nil)
      assert resp.status == 401, String.slice(resp.resp_body, 0, 300)
      assert error(resp)["code"] == "unauthorized"
    end

    test "a heatmap, a diff, or two heatmaps under the body cap whose HTML passes 16 MiB get 413 render_too_large",
         %{token: token} do
      heatmap = fn side ->
        %{"type" => "heatmap", "cells" => List.duplicate(List.duplicate(0.5, side), side)}
      end

      text = String.duplicate("+  line(code)\n", 130_000)

      half = post_render(Jason.encode!(doc([heatmap.(480)])), token)
      assert half.status == 200

      assert byte_size(Jason.decode!(half.resp_body)["html"]) in div(
               BulldocsIngestController.max_render_html_bytes(),
               2
             )..BulldocsIngestController.max_render_html_bytes()

      for blocks <- [
            [golden("divider"), heatmap.(690)],
            [golden("divider"), Map.put(golden("diff"), "diff", text)],
            [heatmap.(480), heatmap.(480)]
          ] do
        body = Jason.encode!(doc(blocks))
        assert byte_size(body) <= Endpoint.render_body_length()
        resp = post_render(body, token)

        assert resp.status == 413,
               "#{List.last(blocks)["type"]}: #{String.slice(resp.resp_body, 0, 200)}"

        assert error(resp)["code"] == "render_too_large"

        assert error(resp)["details"]["limit_bytes"] ==
                 BulldocsIngestController.max_render_html_bytes()

        refute resp.resp_body =~ "<"
      end
    end

    test "no token, a bad token and a read-only token each get 401 with a reason" do
      for token <- [nil, "not-a-token", read_token!()] do
        resp = post_render(Jason.encode!(doc(golden_blocks())), token)
        assert resp.status == 401
        assert error(resp)["code"] == "unauthorized"
        assert error(resp)["message"] =~ "token"
        refute Map.has_key?(Jason.decode!(resp.resp_body), "html")
      end
    end
  end

  describe "a doc at a field's limit" do
    test "is answered in under 1 s and 100 MB of heap: 422 past the schema, else the HTML",
         %{token: token} do
      for {name, block} <- limit_docs() do
        body = Jason.encode!(doc([block]))
        {us, resp} = bounded(fn -> post_render(body, token) end)

        assert name in ["tool diff", "multi edit"] or us < 1_000_000,
               "#{name} took #{div(us, 1000)} ms"

        cond do
          name == "toc" ->
            assert resp.status == 422

            assert error(resp)["violations"] == [
                     %{"code" => "value_not_allowed", "path" => "/blocks/0/depth"}
                   ]

          name in ["nested columns", "nested section", "nested strong"] ->
            assert resp.status == 422
            assert [%{"code" => "too_deep"}] = error(resp)["violations"]

          true ->
            assert resp.status == 200, "#{name}: #{String.slice(resp.resp_body, 0, 200)}"
            assert Jason.decode!(resp.resp_body)["html"] =~ "<"
        end
      end
    end
  end
end
