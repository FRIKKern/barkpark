defmodule BarkparkWeb.Plugs.PaperEtagPrivateValueTest do
  @moduledoc """
  #36305: the paper reader's ETag must not tell an anonymous reader anything
  about a private pinned value.

  The stored content carries the pinned fallback of a bound field even when an
  anonymous reader may not see it. These pins show that the tag keys only what
  the anonymous reader sees (two papers that differ only in the private value
  share a tag, so it is no change oracle), that it is keyed with a server-side
  secret (no offline hash of a candidate matches it), that it still follows
  visible changes, including a schema change that hides a field, and that one
  request looks the bound targets up once.
  """

  use BarkparkWeb.ConnCase, async: false

  import Barkpark.AccountsFixtures

  alias Barkpark.{Content, EpicFleet, QueryCounter, Repo, Tenancy}
  alias Barkpark.Content.{BoundValues, Document, Envelope, Papers}
  alias BarkparkWeb.Plugs.PaperRevisionHeaders

  @dataset "test"
  @slug "etag-oracle-host"
  @path "/d/#{@dataset}/papers/#{@slug}"
  @secret "kestrelwick"
  @other_guess "marrowfield"

  setup do
    workspace = Tenancy.get_default_workspace()
    owner = register_user("etag-oracle-owner@example.com").id
    {:ok, _} = Tenancy.Auth.create_membership(workspace.id, owner, "member", "user")

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "paper",
          "title" => "Paper",
          "visibility" => "public",
          "fields" => [%{"name" => "note", "type" => "string"}]
        },
        @dataset
      )

    metric_schema = %{
      "name" => "etag_metric",
      "title" => "Metric",
      "visibility" => "public",
      "fields" => [%{"name" => "reading", "type" => "string"}]
    }

    {:ok, _} = Content.upsert_schema(metric_schema, @dataset)

    {:ok, _} =
      Content.create_document(
        "etag_metric",
        %{"doc_id" => "etag-target", "title" => "Metric", "reading" => @secret},
        @dataset
      )

    {:ok, _} = Content.publish_document("etag-target", "etag_metric", @dataset)

    {:ok, paper} =
      Content.upsert_paper(
        Barkpark.LabelFixtures.paper_attrs(%{
          slug: @slug,
          dataset: @dataset,
          blocks: blocks(@secret, "Ordinary paper prose ")
        })
      )

    # A write refuses to bind a field that is already private, so the field
    # turns private after the paper pinned its value. From then on an anonymous
    # reader sees neither the live value nor the pinned fallback.
    {:ok, _} =
      metric_schema
      |> put_in(["fields", Access.at(0), "private"], true)
      |> put_in(["fields", Access.at(0), "readable_by"], [owner])
      |> Content.upsert_schema(@dataset)

    %{paper: Repo.get!(Document, paper.id), workspace: workspace}
  end

  test "the pinned value is really hidden from an anonymous reader", %{paper: paper} do
    conn = get(scoped_conn(), @path)

    assert html_response(conn, 200) =~ "Ordinary paper prose"
    refute html_response(conn, 200) =~ @secret
    refute Jason.encode!(redacted(paper)) =~ @secret
    assert BoundValues.visible_pairs(paper, nil) == []
  end

  test "no offline hash of a candidate content confirms the private pinned value",
       %{paper: paper} do
    [etag] = get_resp_header(get(scoped_conn(), @path), "etag")
    assert ["W/\"hmac:" <> content_part, _build, _bucket] = String.split(etag, ".")

    # Everything an attacker could rebuild from the visible page, plus a guess.
    # The right guess IS the stored content, so a plain digest would match.
    for guess <- [@secret, @other_guess] do
      candidate = %{paper | content: content_with(paper, guess)}
      offline_inputs = [candidate.content, validator(candidate)]

      for input <- offline_inputs do
        refute content_part == EpicFleet.canonical_digest(input)
        refute content_part == sha256_hex(EpicFleet.canonical_json(input))
      end
    end

    # The tag still binds exactly these inputs, keyed by the server.
    assert content_part == PaperRevisionHeaders.content_mac(validator(paper))
  end

  test "the mac depends on the server's secret_key_base", %{paper: paper} do
    input = validator(paper)
    mac = PaperRevisionHeaders.content_mac(input)
    secret = BarkparkWeb.Endpoint.config(:secret_key_base)

    assert is_binary(secret)
    assert PaperRevisionHeaders.content_mac(input, secret) == mac
    refute PaperRevisionHeaders.content_mac(input, String.duplicate("x", 64)) == mac
  end

  test "papers that differ only in the private pinned value give the anonymous reader the same tag",
       %{paper: paper} do
    [first] = get_resp_header(get(scoped_conn(), @path), "etag")

    swapped = update_content!(paper, content_with(paper, @other_guess))
    [second] = get_resp_header(get(scoped_conn(), @path), "etag")

    refute paper.content == swapped.content

    # What an anonymous reader can see is identical...
    assert redacted(paper) == redacted(swapped)
    assert BoundValues.visible_pairs(paper, nil) == BoundValues.visible_pairs(swapped, nil)

    # ...so is the tag: it is no oracle for when a hidden value changes, or
    # whether it went back to an earlier one.
    assert first == second

    # It is the keyed mac of that shared anonymous view, never a plain digest.
    assert ["W/\"hmac:" <> content_part, _build, _bucket] = String.split(first, ".")
    assert content_part == PaperRevisionHeaders.content_mac(validator(swapped))

    for p <- [paper, swapped] do
      refute first =~ EpicFleet.canonical_digest(validator(p))
    end
  end

  test "a schema change that hides a field changes the tag of a paper without bindings" do
    slug = "etag-plain-host"
    path = "/d/#{@dataset}/papers/#{slug}"

    {:ok, plain} =
      Content.upsert_paper(
        Barkpark.LabelFixtures.paper_attrs(%{
          slug: slug,
          dataset: @dataset,
          blocks: [
            %{
              "id" => "plain",
              "type" => "paragraph",
              "content" => [%{"type" => "text", "value" => "Plain prose"}]
            }
          ]
        })
      )

    plain = Repo.get!(Document, plain.id)
    plain = update_content!(plain, Map.put(plain.content, "note", "a note"))
    refute BoundValues.reader_refetch?([plain.content["blocks"], plain.content["body"]])
    assert Papers.anonymous_content(plain, schema(plain))["note"] == "a note"

    [before] = get_resp_header(get(scoped_conn(), path), "etag")

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "paper",
          "title" => "Paper",
          "visibility" => "public",
          "fields" => [%{"name" => "note", "type" => "string", "private" => true}]
        },
        @dataset
      )

    refute Map.has_key?(Papers.anonymous_content(plain, schema(plain)), "note")

    changed = scoped_conn() |> put_req_header("if-none-match", before) |> get(path)
    assert changed.status == 200
    assert [later] = get_resp_header(changed, "etag")
    refute later == before
  end

  test "a visible change changes the ETag; unchanged content keeps it and 304s",
       %{paper: paper} do
    conn200 = get(scoped_conn(), @path)
    [etag] = get_resp_header(conn200, "etag")
    assert [^etag] = get_resp_header(get(scoped_conn(), @path), "etag")

    conn304 = scoped_conn() |> put_req_header("if-none-match", etag) |> get(@path)
    assert conn304.status == 304
    assert conn304.resp_body == ""
    assert get_resp_header(conn304, "etag") == [etag]
    assert get_resp_header(conn304, "content-security-policy") == []

    update_content!(paper, Map.put(paper.content, "blocks", blocks(@secret, "Edited prose ")))

    changed = scoped_conn() |> put_req_header("if-none-match", etag) |> get(@path)
    assert html_response(changed, 200) =~ "Edited prose"
    assert [new_etag] = get_resp_header(changed, "etag")
    refute new_etag == etag

    assert (scoped_conn() |> put_req_header("if-none-match", new_etag) |> get(@path)).status ==
             304
  end

  test "one request looks the bound targets up once" do
    {_conn, events} =
      QueryCounter.capture(fn ->
        Plug.Test.conn(:get, @path) |> PaperRevisionHeaders.call([])
      end)

    target_lookups =
      Enum.count(events, fn event ->
        event.source == "documents" and to_string(event.query) =~ ~s("doc_id" = ANY()
      end)

    assert target_lookups == 1, inspect(Enum.map(events, & &1.query), pretty: true)
  end

  defp blocks(pinned, prose) do
    [
      %{
        "id" => "inline",
        "type" => "paragraph",
        "content" => [
          %{"type" => "text", "value" => prose},
          %{
            "type" => "valueref",
            "target" => "etag-target",
            "field" => "reading",
            "fallback" => pinned,
            "children" => [%{"type" => "text", "value" => pinned}]
          }
        ]
      }
    ]
  end

  defp content_with(paper, pinned) do
    paper.content
    |> Jason.encode!()
    |> String.replace(@secret, pinned)
    |> Jason.decode!()
  end

  defp update_content!(paper, content) do
    paper
    |> Ecto.Changeset.change(content: content)
    |> Repo.update!()
    |> then(&Repo.get!(Document, &1.id))
  end

  defp schema(paper), do: Papers.reader_schema(paper, paper.type, paper.dataset)

  defp redacted(paper), do: Envelope.redact_content(paper, schema(paper), nil)

  # What the plug keys for a paper with bindings: the anonymous view only,
  # then the reader theme.
  defp validator(paper),
    do: [
      [redacted(paper), BoundValues.visible_pairs(paper, nil)],
      Tenancy.workspace_theme(Tenancy.get_workspace_by_id(paper.workspace_id))
    ]

  defp sha256_hex(bin), do: :sha256 |> :crypto.hash(bin) |> Base.encode16(case: :lower)
end
