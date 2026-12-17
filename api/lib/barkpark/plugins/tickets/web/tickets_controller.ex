defmodule BarkparkWeb.TicketsController do
  @moduledoc """
  HTTP surface for Barkpark Tickets (charter Decisions 2, 3, 5).

  Two disjoint personas over one `/v1/tickets` noun:

    * **Submitter** (key-holder) — authenticated by `conn.assigns[:ticket_key]`,
      the key row the sibling `RequireTicketKey` plug resolves from a `bptk_…`
      bearer. A key sees ONLY its own tickets.

        POST /v1/tickets                 :create     file a ticket (first message)
        GET  /v1/tickets                 :index_own  list mine
        GET  /v1/tickets/:id             :show_own   read the thread (stamps seen)
        POST /v1/tickets/:id/messages    :reply      reply (auto-reopens)

    * **Operator** — normal bearer-token auth (the `:token_root` bucket), write
      tier for reads too (owner ruling #24).

        GET  /v1/tickets/inbox           :inbox          triage feed
        GET  /v1/tickets/inbox/:id       :show_operator  read one thread
        POST /v1/tickets/:id/answer      :answer         answer (+ optional close:true)
        POST /v1/tickets/:id/close       :close          close

  ## Identity comes from the credential, never the body

  The submitter's name is the key's `name`; the operator's name is the token's
  `label`. Neither is ever read from the request body, and `status` is derived
  by `Thread.transition/2` — a client cannot set it. That is what makes a
  leaked key spam and never data.

  ## Worktree note

  The routes above are declared by `Barkpark.Plugins.Tickets.register_routes/1`
  but mount only once the sibling auth slice adds the `:ticket_key` bucket and
  the plugin is enabled. In THIS worktree the controller is unit-tested by
  invoking its actions directly with a hand-assigned `:ticket_key` (submitter)
  or scope assigns (operator).
  """

  use BarkparkWeb, :controller

  require Logger

  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]

  alias Barkpark.Auth.ApiToken
  alias Barkpark.Content.Document
  alias Barkpark.Plugins.Tickets.{Thread, Triage}
  alias BarkparkWeb.ErrorResponse

  @default_dataset "production"

  # Owner ruling #24 (2026-10-03, task-eec10eeab544e619 Q1): the operator inbox
  # holds outside submitters' personal data, so READING it needs the same write
  # tier as answering a ticket. `:answer` / `:close` are POSTs and already pass
  # the bucket's `RequireWriteForMutation`; the two GET reads did not, so a
  # read-only token or a viewer-role member read every thread. Same plug, same
  # 403 `forbidden` envelope, same grant/account arms as the write routes.
  plug BarkparkWeb.Plugs.RequireWritePermission when action in [:inbox, :show_operator]

  # ── Submitter surface (auth: conn.assigns[:ticket_key]) ──────────────────

  @doc "POST /v1/tickets — file a ticket with its first message."
  def create(conn, params) do
    with_key(conn, fn key ->
      attrs = %{
        subject: params["subject"],
        body: params["body"],
        attachments: params["attachments"]
      }

      case Thread.create(key, attrs) do
        {:ok, %Document{} = ticket} ->
          Thread.emit_event(ticket, "ticket.created")
          render_ticket(conn, ticket, :created)

        {:error, :subject_required} ->
          bad_request(conn, "subject is required")

        {:error, :body_required} ->
          bad_request(conn, "body is required")

        {:error, limit}
        when limit in [:subject_too_long, :body_too_long, :too_many_attachments] ->
          limit_exceeded(conn, limit)

        {:error, reason} ->
          # Log the real reason; never echo internals (changesets, scope
          # details) to a low-trust key-holder.
          Logger.warning("tickets: create failed: #{inspect(reason)}")
          unprocessable(conn, "create_failed", "could not create the ticket")
      end
    end)
  end

  @doc "GET /v1/tickets — the key's own tickets, newest-touched first."
  def index_own(conn, _params) do
    with_key(conn, fn key ->
      rows =
        key
        |> Thread.list_for_key()
        |> Enum.map(&summary(Thread.to_map(&1)))

      json(conn, %{ok: true, tickets: rows})
    end)
  end

  @doc "GET /v1/tickets/:id — read one thread; stamps the delivery signal."
  def show_own(conn, %{"id" => id}) do
    with_key(conn, fn key ->
      case Thread.get_for_key(key, id) do
        {:ok, ticket} ->
          # Stamp submitter_seen_at when the answer is waiting to be read. Best
          # effort: a failed stamp must never fail the read the key came for.
          seen =
            case Thread.stamp_seen(ticket) do
              {:ok, updated} -> updated
              _ -> ticket
            end

          render_ticket(conn, seen)

        {:error, :not_found} ->
          not_found(conn)
      end
    end)
  end

  @doc "POST /v1/tickets/:id/messages — submitter reply (auto-reopens)."
  def reply(conn, %{"id" => id} = params) do
    with_key(conn, fn key ->
      case Thread.get_for_key(key, id) do
        {:ok, ticket} ->
          author = {"submitter", key_name(key)}
          # The pre-append status decides whether this reply actually REOPENS
          # the ticket — only then is a `ticket.reopened` event honest. A reply
          # on a still-open ticket changes nothing semantically (the generic
          # document-update broadcast already covers it).
          was_settled? = Map.get(ticket.content || %{}, "status") in ["answered", "closed"]

          case Thread.append(ticket, author, params["body"], params["attachments"] || []) do
            {:ok, %Document{} = updated} ->
              if was_settled?, do: Thread.emit_event(updated, "ticket.reopened")
              render_ticket(conn, updated)

            {:error, :body_required} ->
              bad_request(conn, "body is required")

            {:error, :thread_full} ->
              thread_full(conn)

            {:error, limit} when limit in [:body_too_long, :too_many_attachments] ->
              limit_exceeded(conn, limit)

            {:error, reason} ->
              Logger.warning("tickets: reply failed: #{inspect(reason)}")
              unprocessable(conn, "reply_failed", "could not add the reply")
          end

        {:error, :not_found} ->
          not_found(conn)
      end
    end)
  end

  # ── Operator surface (normal token auth) ─────────────────────────────────

  @doc "GET /v1/tickets/inbox — triage feed, what-needs-answering first."
  def inbox(conn, _params) do
    with_dataset(conn, fn dataset ->
      now = DateTime.utc_now()

      rows =
        dataset
        |> Thread.list_for_operator(scope_opts(conn))
        |> Enum.map(&Thread.to_map/1)
        |> Triage.inbox_order()
        |> Enum.map(&inbox_row(&1, now))

      json(conn, %{ok: true, tickets: rows})
    end)
  end

  @doc "GET /v1/tickets/inbox/:id — operator reads one thread."
  def show_operator(conn, %{"id" => id}) do
    with_operator_ticket(conn, id, &render_ticket(conn, &1))
  end

  @doc "POST /v1/tickets/:id/answer — operator answers; body `close: true` chains a close."
  def answer(conn, %{"id" => id} = params) do
    with_operator_ticket(conn, id, fn ticket ->
      # The append + optional chained close + `ticket.answered`/`ticket.closed`
      # emission is orchestrated in ONE place (`Thread.operator_answer`) so the
      # HTTP surface and the Studio inbox stay semantically identical. Truthy
      # close = the JSON boolean `true` or the string "true".
      opts = [
        close: params["close"] in [true, "true"],
        attachments: params["attachments"] || []
      ]

      case Thread.operator_answer(ticket, operator_label(conn), params["body"], opts) do
        {:ok, %Document{} = result} ->
          render_ticket(conn, result)

        {:error, :body_required} ->
          bad_request(conn, "body is required")

        {:error, :thread_full} ->
          thread_full(conn)

        {:error, limit} when limit in [:body_too_long, :too_many_attachments] ->
          limit_exceeded(conn, limit)

        {:error, reason} ->
          Logger.warning("tickets: answer failed: #{inspect(reason)}")
          unprocessable(conn, "answer_failed", "could not add the answer")
      end
    end)
  end

  @doc "POST /v1/tickets/:id/close — operator closes."
  def close(conn, %{"id" => id}) do
    with_operator_ticket(conn, id, fn ticket ->
      case Thread.operator_close(ticket) do
        {:ok, %Document{} = closed} ->
          render_ticket(conn, closed)

        {:error, reason} ->
          Logger.warning("tickets: close failed: #{inspect(reason)}")
          unprocessable(conn, "close_failed", "could not close the ticket")
      end
    end)
  end

  # ── Credential extraction (identity from the credential, never the body) ─

  # Run `fun.(key)` with the resolved ticket key, or short-circuit to a 401 conn
  # when no key is assigned. Keeps every submitter action returning a conn even
  # on the auth-miss path.
  defp with_key(conn, fun) do
    case conn.assigns[:ticket_key] do
      nil -> unauthorized(conn)
      key -> fun.(key)
    end
  end

  defp key_name(key), do: Map.get(key, :name) || Map.get(key, "name") || "submitter"

  # The operator's authored name is the token's label (then name), never a body
  # field. Falls back to a generic "operator" when neither is set.
  defp operator_label(conn) do
    case conn.assigns[:api_token] do
      %{label: label} when is_binary(label) and label != "" -> label
      %{name: name} when is_binary(name) and name != "" -> name
      _ -> "operator"
    end
  end

  # ── Rendering ────────────────────────────────────────────────────────────

  defp render_ticket(conn, %Document{} = doc, status \\ :ok) do
    conn
    |> put_status(status)
    |> json(%{ok: true, ticket: Thread.to_map(doc)})
  end

  # Submitter list row: drop the full thread + internal key_id, keep the
  # at-a-glance fields.
  defp summary(map) do
    Map.drop(map, [:messages, :key_id])
  end

  # Operator inbox row: the summary plus the waiting age and an explicit seen
  # signal so "who has waited longest / did they get the answer" is one read.
  defp inbox_row(map, now) do
    map
    |> summary()
    |> Map.put(:waiting_age_seconds, Triage.waiting_age(map, now))
    |> Map.put(:seen, not is_nil(map.submitter_seen_at))
  end

  # Semantic ticket-lifecycle events (`ticket.created/answered/reopened/closed`)
  # are emitted through `Thread.emit_event/2` — the single shared seam both this
  # controller and the Studio inbox use, so no forked emitter drifts out of sync.

  # ── Scope / dataset ──────────────────────────────────────────────────────

  # Run `fun.(dataset)` with the request's dataset, or answer 400
  # `malformed_dataset` when it is not a string (#25960).
  defp with_dataset(conn, fun) do
    case dataset(conn) do
      {:ok, dataset} -> fun.(dataset)
      {:error, :malformed_dataset} -> malformed_dataset(conn)
    end
  end

  # Run `fun.(ticket)` with the operator-visible ticket, else 400 / 404.
  defp with_operator_ticket(conn, id, fun) do
    with_dataset(conn, fn dataset ->
      case Thread.get_for_operator(id, dataset, scope_opts(conn)) do
        {:ok, ticket} -> fun.(ticket)
        {:error, :not_found} -> not_found(conn)
      end
    end)
  end

  # Reads an optional `dataset` override, defaulting to production. Robust to
  # a conn whose params were never fetched (e.g. a direct action-unit test):
  # an unfetched params struct is treated as "no override".
  #
  # The caller controls the param's TYPE, not just its value: `?dataset[]=x`
  # parses to a list, `?dataset[a]=x` to a map, and a JSON body may send any
  # JSON value. Each reached the Ecto query as-is and raised
  # `Ecto.Query.CastError` instead of returning the `malformed_dataset` 400
  # envelope. Only a string is a dataset; the same rule as
  # `TicketsAttachmentsController.operator_dataset/1`.
  defp dataset(conn) do
    case conn.params do
      params when is_map(params) and not is_struct(params) ->
        case Map.get(params, "dataset") do
          nil -> {:ok, default_dataset(conn)}
          dataset when is_binary(dataset) -> {:ok, dataset}
          _ -> {:error, :malformed_dataset}
        end

      _ ->
        {:ok, default_dataset(conn)}
    end
  end

  # A dataset-bound token's default is its own dataset, never production: a
  # request that names none is not stopped by the request-level fence.
  defp default_dataset(conn),
    do: ApiToken.bound_dataset(conn.assigns[:api_token]) || @default_dataset

  # ── Error envelopes ──────────────────────────────────────────────────────

  defp unauthorized(conn) do
    conn
    |> put_status(:unauthorized)
    |> json(%{ok: false, reason: "unauthorized", message: "a ticket key is required"})
  end

  defp not_found(conn) do
    conn
    |> put_status(:not_found)
    |> json(%{ok: false, reason: "not_found", message: "ticket not found"})
  end

  defp bad_request(conn, message) do
    conn
    |> put_status(:bad_request)
    |> json(%{ok: false, reason: "bad_request", message: message})
  end

  # Same envelope as `TicketsAttachmentsController`'s `:malformed_dataset`.
  defp malformed_dataset(conn) do
    ErrorResponse.emit_custom(conn, 400, "malformed", "'dataset' must be a string", %{
      reason: "malformed_dataset"
    })
  end

  defp unprocessable(conn, reason, message) do
    conn
    |> put_status(:unprocessable_entity)
    |> json(%{ok: false, reason: reason, message: message})
  end

  # Field-bound violations from the low-trust surface — say exactly which
  # bound was hit, and what to do instead. Mirrors Thread's caps.
  defp limit_exceeded(conn, :subject_too_long),
    do: unprocessable(conn, "subject_too_long", "subject is too long (max 200 bytes)")

  defp limit_exceeded(conn, :body_too_long),
    do: unprocessable(conn, "body_too_long", "body is too long (max 64 KB)")

  defp limit_exceeded(conn, :too_many_attachments),
    do: unprocessable(conn, "too_many_attachments", "too many attachments (max 10 per message)")

  defp thread_full(conn) do
    conn
    |> put_status(:unprocessable_entity)
    |> json(%{
      ok: false,
      reason: "thread_full",
      message: "this ticket's thread is full — open a fresh ticket"
    })
  end
end
