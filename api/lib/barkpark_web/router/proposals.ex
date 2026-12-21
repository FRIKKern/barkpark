defmodule BarkparkWeb.Router.Proposals do
  @moduledoc false

  defmacro proposal_routes do
    quote do
      # :user_auth supplies JSON negotiation, rate limiting and the session.
      # ProposalService owns apply/undo replay, after the browser-only check.
      pipeline :proposal_write do
        plug(BarkparkWeb.Plugs.OptionalSessionToken, strict_on_presented: true)
        plug(BarkparkWeb.Plugs.ResolveWorkspace)
        plug(BarkparkWeb.Plugs.ResolveProject)
        plug(BarkparkWeb.Plugs.TenantLogMetadata)
        plug(BarkparkWeb.Plugs.RequireBearerOrSessionToken)
        plug(BarkparkWeb.Plugs.RequireWithinQuota)
      end

      scope "/w/:workspace_slug/p/:project_slug/v1/data/proposals/:dataset/:type", BarkparkWeb do
        pipe_through(:scoped_api)

        get("/", ProposalController, :index)
        get("/:id", ProposalController, :show)
      end

      scope "/w/:workspace_slug/p/:project_slug/v1/data/proposals/:dataset/:type", BarkparkWeb do
        pipe_through([:user_auth, :proposal_write])

        post("/", ProposalController, :propose)

        scope "/:id" do
          pipe_through(:require_write)

          post("/apply", ProposalController, :approve)
          post("/reject", ProposalController, :reject)
          post("/undo", ProposalController, :undo)
          post("/publish", ProposalController, :publish)
        end
      end
    end
  end
end
