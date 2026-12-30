defmodule BarkparkWeb.Studio.PublishReview do
  @moduledoc "A frozen review for an explicit Publish press, shared by Classic, Beta and Desk."
  use Phoenix.Component
  use Gettext, backend: BarkparkWeb.Gettext
  import Phoenix.LiveView, only: [put_flash: 3]

  alias Barkpark.Content
  alias Barkpark.Content.PublishApproval
  alias BarkparkWeb.Studio.Desk.ReviewChanges
  alias BarkparkWeb.Studio.StudioLive.{PostIdentity, Shared}

  def close(socket), do: assign(socket, :publish_review, nil)

  # Route the second press through the same Caps, identity and validation
  # checks. A delayed click must never confirm a replacement dialog.
  def press(params, socket, event, run) do
    case {params["confirm_review"], socket.assigns[:publish_review]} do
      {nil, _} ->
        run.(close(socket))

      {nonce, %{nonce: nonce, event: ^event, reviews: reviews, pane: pane}}
      when is_binary(nonce) ->
        context = socket.assigns.publish_review[:context] || %{}

        if pane == params["pane"] and matches_context?(context, params) do
          approvals =
            Map.new(reviews, fn r -> {r.id, %{"confirm" => true, "review" => r.review}} end)

          {:noreply, next} = socket |> close() |> assign(:confirming_publish, approvals) |> run.()
          {:noreply, assign(next, :confirming_publish, nil)}
        else
          stale(socket)
        end

      _ ->
        stale(socket)
    end
  end

  # Comment controls name both the thread and the requested state. A delayed or
  # altered confirmation must never fall through to another thread's live action.
  defp matches_context?(%{id: id, state: state, scope: scope}, params),
    do: params["id"] == id and params["state"] == state and params["scope"] == scope

  defp matches_context?(_, _), do: true

  defp stale(socket),
    do:
      {:noreply,
       put_flash(close(socket), :error, gettext("Review the current version before publishing."))}

  def opts(socket, id, opts) do
    approval = (socket.assigns[:confirming_publish] || %{})[Content.published_id(id)]
    Keyword.put(opts, :publish_approval, approval)
  end

  def ask(socket, event, type, ids, pane \\ nil, context \\ %{}) do
    opts =
      [name_tag: event == "publish" and type == "tag", comment_state: context[:state]] ++
        Shared.hook_opts(socket)

    with {:ok, reviews} <- collect(ids, type, socket.assigns.dataset, opts, event) do
      review = %{
        nonce: Ecto.UUID.generate(),
        event: event,
        pane: pane,
        reviews: reviews,
        context: context,
        identity: PostIdentity.of(socket)
      }

      {:noreply, assign(socket, :publish_review, review)}
    else
      error -> refused(socket, error)
    end
  end

  @doc "Say why there is no review to show."
  def refused(socket, {:error, :not_found}) do
    {:noreply,
     put_flash(
       socket,
       :error,
       gettext(
         "That document is no longer there — it may have been discarded, or already published in another tab."
       )
     )}
  end

  def refused(socket, {:error, {:session_conflict, conflict}}),
    do: {:noreply, put_flash(socket, :error, Content.SessionPublish.text(conflict))}

  def refused(socket, {:error, _}) do
    {:noreply,
     put_flash(
       socket,
       :error,
       gettext("Could not review the whole document. Check your access and try again.")
     )}
  end

  defp collect(ids, type, dataset, opts, event) do
    Enum.reduce_while(ids, {:ok, []}, fn id, {:ok, acc} ->
      case PublishApproval.review(id, type, dataset, opts) do
        {:ok, review} -> {:cont, {:ok, [review | acc]}}
        {:error, :not_found} when event == "bulk-publish" -> {:cont, {:ok, acc}}
        error -> {:halt, error}
      end
    end)
  end

  attr :review, :map, default: nil
  attr :target, :any, default: nil
  attr :schema, :any, default: nil

  def dialog(assigns) do
    assigns = assign(assigns, :context, (assigns.review && assigns.review[:context]) || %{})

    ~H"""
    <div :if={@review} id={"publish-review-#{@review.nonce}"} style="position:fixed;inset:0;z-index:10000;background:hsl(var(--primary-hsl) / 0.25);display:grid;place-items:center">
      <section id="publish-review" role="dialog" aria-modal="true" aria-labelledby="publish-heading"
        phx-hook="ModalFocus" phx-target={@target} phx-window-keydown="close-publish-review" phx-key="escape"
        style="box-sizing:border-box;width:min(48rem,94vw);max-height:90vh;overflow:auto;background:var(--bark-base-background,Canvas);color:var(--bark-base-foreground,CanvasText);padding:1.5rem;border-radius:10px;overflow-wrap:anywhere">
        <button type="button" class="btn" style="float:right" phx-target={@target} phx-click="close-publish-review" data-modal-focus>{gettext("Cancel")}</button>
        <h2 id="publish-heading">{gettext("Review changes before publishing")}</h2>
        <article :for={r <- @review.reviews} data-publish-document={r.id} data-diff-digest={r.diffDigest}
          data-draft-revision={r.draftRevision} data-published-revision={r.publishedRevision}>
          <h3>{r.result.title || r.id}</h3>
          <p>{r.type} · {r.publicId}</p>
          <h4>{if r.before, do: gettext("Changes since last publication"), else: gettext("First publication")}</h4>
          <dl :if={r.before} data-publish-diff style="white-space:pre-wrap">
            <div :for={row <- ReviewChanges.publish_fields(r.before, r.result, @schema)} data-field={row.name}>
              <dt><strong>{row.name}</strong></dt>
              <dd :if={row.before != :error}><del>{display(row.before)}</del></dd>
              <dd :if={row.after != :error}><ins>{display(row.after)}</ins></dd>
              <dd :if={row.after == :error}>{gettext("Removed")}</dd>
            </div>
          </dl>
          <h4>{gettext("Full public version")}</h4>
          <dl data-publish-result>
            <div :for={row <- ReviewChanges.publish_fields(nil, r.result, @schema)} data-field={row.name}>
              <dt><strong>{row.name}</strong></dt>
              <dd style="white-space:pre-wrap">{display(row.after)}</dd>
            </div>
          </dl>
        </article>
        <p :if={@review.reviews == []}>{gettext("No drafts to publish.")}</p>
        <button class="btn" type="button" phx-target={@target} phx-click="close-publish-review">{gettext("Cancel")}</button>
        <button class="btn primary" id="approve-publication" type="button" phx-target={@target} phx-click={@review.event}
          phx-value-confirm_review={@review.nonce} phx-value-_bp_doc={@review.identity} phx-value-pane={@review.pane}
          phx-value-id={@context[:id]} phx-value-state={@context[:state]} phx-value-scope={@context[:scope]}>
          {if @context[:at], do: gettext("Approve and schedule for %{time}", time: @context.at), else: gettext("Approve and publish")}
        </button>
      </section>
    </div>
    """
  end

  defp display({:ok, value}), do: Jason.encode!(value, pretty: true)
end
