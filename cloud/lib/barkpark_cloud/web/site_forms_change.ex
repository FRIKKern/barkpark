defmodule BarkparkCloud.Web.SiteFormsChange do
  @moduledoc """
  What `PUT /v1/sites/:id/forms` may ask for, and the answers only that route
  has. The route itself holds the team and ability gate and writes the response.

  Three requests:

    * `{enabled}` turns the form on or off. When a published endpoint has to
      change, the answer is 409 `publish_review_required` with
      `review: {before, result, review, draft_revision}`. Show `before` and
      `result` whole.
    * `{enabled, publishApproval: {review, confirm: true}}` is the yes.
    * `{discard_draft: draft_revision}` is the no. It answers
      `{discarded: false}` when somebody has changed the draft, so it stays.

  Refusals besides the ones all forms routes share (`forms_refusal/2` in the
  router):

    * 409 `unpublished_changes` / `publish_review_stale`: somebody else's change
      stands in the way, or the review is older than 30 minutes. Ours was not
      made.
    * 409 `draft_left`: ours was not made, but a draft of it may be on the box.
    * 502 `publish_unconfirmed`: published, but the read afterwards failed.

  The box's rule: `docs/contracts/publish-approval.md`.
  """

  alias BarkparkCloud.Registry
  alias BarkparkCloud.Registry.{Barkpark, Site}
  alias BarkparkCloud.Sites.Forms

  @doc """
  Does what the request body asks.

    * `{:ok, site, barkpark, endpoint}`: the box holds `endpoint` now, and the
      control plane's bit follows it.
    * `{:answer, status, body}`: the whole answer.
    * `:invalid`: the body asks for none of the three. No box call was made.
    * `{:error, reason}`: a changeset, or a reason all forms routes share.
  """
  @spec run(Site.t(), map()) ::
          {:ok, Site.t(), Barkpark.t() | nil, map()}
          | {:answer, pos_integer(), map()}
          | :invalid
          | {:error, term()}
  def run(%Site{} = site, params) do
    case params do
      %{"enabled" => enabled, "publishApproval" => %{"review" => review, "confirm" => true}}
      when is_boolean(enabled) and is_binary(review) ->
        put(site, enabled, review)

      %{"enabled" => enabled} = body
      when is_boolean(enabled) and not is_map_key(body, "publishApproval") ->
        put(site, enabled, nil)

      %{"discard_draft" => revision} when is_binary(revision) and revision != "" ->
        discard(site, revision)

      _ ->
        :invalid
    end
  end

  # The box write happens FIRST; the bit moves only after the box accepted it,
  # so it never names an endpoint the box does not hold. It follows what the box
  # answers, not `enabled` in the request.
  defp put(site, enabled, review) do
    bp = Registry.get_barkpark(site.barkpark_id)

    with {:ok, endpoint} <- Forms.put_endpoint(site, bp, enabled, review),
         {:ok, updated} <- Registry.set_site_forms_enabled(site, endpoint.enabled) do
      {:ok, updated, bp, endpoint}
    else
      {:review, review} -> {:answer, 409, %{error: "publish_review_required", review: review}}
      {:error, :unpublished_changes} -> {:answer, 409, %{error: "unpublished_changes"}}
      {:error, :publish_review_stale} -> {:answer, 409, %{error: "publish_review_stale"}}
      {:error, :draft_left} -> {:answer, 409, %{error: "draft_left"}}
      {:error, :publish_unconfirmed} -> {:answer, 502, %{error: "publish_unconfirmed"}}
      {:error, _} = shared -> shared
    end
  end

  defp discard(site, revision) do
    bp = Registry.get_barkpark(site.barkpark_id)

    with {:ok, discarded} <- Forms.discard_draft(site, bp, revision),
         do: {:answer, 200, %{discarded: discarded}}
  end
end
