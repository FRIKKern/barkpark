defmodule BarkparkWeb.Router.DocumentSaves do
  @moduledoc false

  defmacro document_save_routes do
    actions =
      quote do
        post("/ops/open", DocumentSaveController, :open)
        post("/ops/settle", DocumentSaveController, :settle)
        post("/ops/close", DocumentSaveController, :close)
        post("/fields/:field/ops/open", DocumentSaveController, :open)
        post("/fields/:field/ops/settle", DocumentSaveController, :settle)
        post("/fields/:field/ops/close", DocumentSaveController, :close)
      end

    quote do
      # The same grants and quota checks as scoped_mutate. These requests
      # have their own replay rules and must never enter the HTTP key cache.
      pipeline :scoped_save do
        plug(:fetch_session)
        plug(BarkparkWeb.Plugs.AcceptBarkparkVendor)
        plug(:accepts, ["json"])
        plug(BarkparkWeb.Plugs.ErrorEnvelopeNegotiation)
        plug(BarkparkWeb.Plugs.RateLimit)
        plug(BarkparkWeb.Plugs.OptionalSessionToken, strict_on_presented: true)
        plug(BarkparkWeb.Plugs.RequireShareEditToken, surface: :docs)
        plug(BarkparkWeb.Plugs.ResolveWorkspace)
        plug(BarkparkWeb.Plugs.ResolveProject)
        plug(BarkparkWeb.Plugs.TenantLogMetadata)
        plug(BarkparkWeb.Plugs.RequireBearerOrSessionToken)
        plug(BarkparkWeb.Plugs.RequireWithinQuota)
        plug(BarkparkWeb.Plugs.RequireWritePermission)
      end

      scope "/v1/data/doc/:dataset/:type/:doc_id", BarkparkWeb do
        pipe_through([:api, :require_token, :flat_within_quota, :require_write])
        unquote(actions)
      end

      scope "/w/:workspace_slug/p/:project_slug/v1/data/doc/:dataset/:type/:doc_id",
            BarkparkWeb do
        pipe_through([:scoped_save])
        unquote(actions)
      end
    end
  end
end
