defmodule BarkparkWeb.BulldocsSourceController do
  @moduledoc """
  Capability-bound canonical source for the embedded Paper readers.

  The endpoint is mounted beside each public/scoped Paper route and therefore
  inherits that route's membership/share boundary. It never exposes the broad
  document API to browser code and returns only the visibility-redacted source
  needed by the TUI/email mirrors.
  """
  use BarkparkWeb, :controller

  alias Barkpark.Content
  alias Barkpark.Content.{CallerContext, Envelope, Papers}
  alias Barkpark.PortableDoc.Bpml.ListItems

  def show(conn, %{"slug" => slug} = params) do
    dataset = requested_dataset(params)
    scope = paper_scope(conn, params)
    perspective = BarkparkWeb.AnonPerspective.resolve(conn, params)
    format = Map.get(params, "format", "json")

    cond do
      format not in ["json", "bpml", "carried"] ->
        conn
        |> put_status(:bad_request)
        |> json(%{
          "error" => %{
            "code" => "unknown_format",
            "message" => "unknown format #{inspect(format)}",
            "hint" =>
              "formats: json (default, the block truth), bpml (the readable isomorphic view) and carried (the list items a push carries back that bpml does not print); derived formats (html) have their own endpoints"
          }
        })

      true ->
        show_paper(conn, slug, dataset, scope, perspective, format)
    end
  end

  defp show_paper(conn, slug, dataset, scope, perspective, format) do
    case fetch_paper(slug, dataset, scope, perspective) do
      nil ->
        send_resp(conn, 404, "not found")

      paper when format in ["bpml", "carried"] ->
        # The working copy: the reader's view (`Papers.BpmlView`), which the
        # push and create answers print and refuse alike. `carried` reads the
        # same view and names its carried items instead of printing it.
        view = Content.Papers.BpmlView.of(paper, dataset, scope, perspective)
        bpml_source(conn, paper, view, format)

      paper ->
        json_source(conn, paper, dataset, scope, perspective)
    end
  end

  # BPML is a VIEW of blocks only: an html-source paper has no block truth to
  # print, so the isomorphic format refuses it.
  defp bpml_source(conn, paper, {:blocks, blocks, fields}, format) do
    # A title-only working copy is for the scoped editor. Keep the public
    # reader's refusal and do not issue a new proof from a carried-items list.
    if Papers.Hollow.hollow?(blocks) and
         (format != "bpml" or
            not BarkparkWeb.PaperJsonView.scoped_read?(conn, CallerContext.from_conn(conn))) do
      refuse(conn, Papers.BpmlView.refusal({:error, :semantic_empty}))
    else
      send_bpml(conn, paper, blocks, fields, format)
    end
  end

  defp bpml_source(conn, _paper, view, _format),
    do: refuse(conn, Content.Papers.BpmlView.refusal(view))

  # The JSON read is what a reader renders (`bp paper view`, `bp paper export`,
  # the mirrors), never pushed back through sync, so the working copy's own
  # refusals do not reach it: the blocks and refusals are the reader source's.
  defp json_source(conn, paper, dataset, scope, perspective) do
    case Content.Papers.reader_source_with_schema(paper, dataset, scope) do
      {{:blocks, blocks}, schema} ->
        resolved =
          Content.Papers.resolve_tasks_in_blocks(blocks, task_scope(paper, perspective), dataset)

        fields = Envelope.render(paper, schema, CallerContext.anonymous())
        title = Content.Papers.BpmlView.title(paper, resolved, fields)
        source_json(conn, paper, title, %{"kind" => "blocks", "blocks" => resolved})

      {{:html, html}, schema} ->
        fields = Envelope.render(paper, schema, CallerContext.anonymous())
        source_json(conn, paper, fields["title"], %{"kind" => "html", "html" => html})

      {{:error, reason}, _schema} ->
        refuse(conn, Content.Papers.BpmlView.read_refusal(reason))
    end
  end

  defp source_json(conn, paper, title, source) do
    json(conn, %{"id" => paper.doc_id, "title" => title, "_rev" => paper.rev, "source" => source})
  end

  defp refuse(conn, body),
    do: conn |> put_status(:unprocessable_entity) |> json(%{"error" => body})

  defp task_scope(paper, perspective) do
    ws_id =
      paper.workspace_id ||
        case Barkpark.Tenancy.get_default_workspace() do
          %{id: id} -> id
          _ -> nil
        end

    [workspace_id: ws_id, project_id: paper.project_id, published_only: perspective == :published]
  end

  # The readable isomorphic view: a complete, self-describing <paper> document
  # as text, with the rev in a header so a working-copy pull can anchor on it.
  # The header carries the PAPER-LEVEL integer rev (content["rev"]) — the value
  # the ops path's if_rev guard compares against — NOT the row's _rev hash
  # (which the JSON envelope already exposes as "_rev").
  defp send_bpml(conn, paper, blocks, fields, format) do
    case Content.Papers.op_rev(paper) do
      {:error, {:unreadable_rev, field}} ->
        rev_unreadable(conn, paper, field)

      {:ok, rev} ->
        # The view's one printer: a print that fails, or does not read back,
        # is the refusal the push gives too.
        case Content.Papers.BpmlView.printed(paper, blocks, fields) do
          {:ok, bpml, _pulled} ->
            carried = ListItems.carried(blocks)

            conn
            |> put_view_headers(rev, bpml)
            |> put_resp_header("x-bpml-carried-count", to_string(length(carried)))
            |> send_view(format, bpml, carried)

          {:refused, body} ->
            conn
            |> put_status(:unprocessable_entity)
            |> json(%{"error" => body})
        end
    end
  end

  # Plug.Head rewrites HEAD to GET. A bodyless response cannot prove a read.
  defp put_view_headers(%{private: %{head_request?: true}} = conn, _rev, _bpml), do: conn

  defp put_view_headers(conn, rev, bpml) do
    conn
    |> put_resp_header("x-paper-rev", to_string(rev))
    |> put_resp_header("x-bpml-view", Content.Papers.BpmlView.hash(bpml))
  end

  # The pull answers the bytes; `carried` answers, for the same bytes (same
  # `x-paper-rev` and `x-bpml-view`), every item the print does not show all of,
  # by block and item id. `x-bpml-carried-count` on both is the whole count, so
  # a client that sees a count above 0 reads `carried` and names every one.
  defp send_view(conn, "carried", _bpml, carried) do
    items = for {block, item} <- carried, do: %{"block" => block, "item" => item}
    json(conn, %{"count" => length(items), "carried" => items})
  end

  defp send_view(conn, _bpml_format, bpml, _carried) do
    conn
    |> put_resp_content_type("text/bpml")
    |> send_resp(200, bpml)
  end

  # An UNREADABLE op-anchor is a failed READ, never a rev. Refusing here (rather
  # than serving some substitute) is what keeps the push side's precondition
  # from ever comparing against a value nobody could derive — the two sides read
  # `Content.Papers.op_rev/1`, the ONE owner, and refuse on the same input.
  defp rev_unreadable(conn, paper, field) do
    conn
    |> put_status(:unprocessable_entity)
    |> json(%{
      "error" => %{
        "code" => "paper_rev_unreadable",
        "message" =>
          "cannot read the op-anchor rev of paper #{paper.doc_id}: #{field} is present but not an integer",
        "hint" =>
          "this paper's #{field} is corrupt; repair it before pulling or pushing a working copy"
      }
    })
  end

  # `/papers/:slug/source` takes `dataset` from the QUERY STRING (only the
  # sibling `/d/:dataset/papers/:slug/source` route carries it as a path
  # segment, where Phoenix's path params win the merge). `?dataset[]=x` decodes
  # to a list and `?dataset[a]=b` to a map; either one reaches
  # `x.dataset == ^dataset` on a :string column and raises Ecto.Query.CastError,
  # which has no Plug.Exception impl → a raw 500 instead of a 404. The dataset
  # is a scope selector with a documented default, so a malformed one fails soft
  # to that default (same guard shape as MetaController.show/2).
  #
  # The share gate is ALIGNED to this: `RequireShareScope.request_dataset/1`
  # resolves the dataset the same way, so an anonymous share reader is checked
  # against the dataset this function returns (task-4f26838232b5ece0).
  defp requested_dataset(params) do
    case Map.get(params, "dataset") do
      ds when is_binary(ds) -> ds
      _ -> Content.paper_default_dataset()
    end
  end

  defp paper_scope(conn, %{"workspace_slug" => _}),
    do: BarkparkWeb.ScopeHelpers.scope_opts(conn)

  defp paper_scope(_conn, _params), do: []

  # Flat public readers are always published-only; AnonPerspective already
  # pins them, and get_public_paper keeps the Default-workspace boundary.
  defp fetch_paper(slug, dataset, [], :published),
    do: fetch_published(slug, dataset, [])

  defp fetch_paper(slug, dataset, [], perspective) do
    case public_scope() do
      nil -> nil
      scope -> fetch_paper(slug, dataset, scope, perspective)
    end
  end

  # Drafts is an overlay: prefer drafts.<published-id>, then fall back to the
  # published row. Raw addresses the exact id the caller supplied.
  defp fetch_paper(slug, dataset, scope, :drafts) do
    published_id = Content.published_id(slug)

    fetch_exact("drafts." <> published_id, dataset, scope) ||
      fetch_exact(published_id, dataset, scope)
  end

  defp fetch_paper(slug, dataset, scope, :raw), do: fetch_exact(slug, dataset, scope)
  defp fetch_paper(slug, dataset, scope, :published), do: fetch_published(slug, dataset, scope)

  defp fetch_published("drafts." <> _slug, _dataset, _scope), do: nil
  defp fetch_published(slug, dataset, []), do: Content.get_public_paper(slug, dataset)
  defp fetch_published(slug, dataset, scope), do: fetch_exact(slug, dataset, scope)

  defp fetch_exact(slug, dataset, scope), do: Content.get_paper(slug, dataset, scope)

  defp public_scope do
    case Barkpark.Tenancy.get_default_workspace() do
      %{id: id} -> [workspace_id: id]
      _ -> nil
    end
  end
end
