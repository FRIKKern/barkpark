defmodule Barkpark.Media.Storage.Access do
  @moduledoc """
  Per-asset delivery and edit permissions (WoodWing-style governance plane).
  """

  alias Barkpark.Accounts.User
  alias Barkpark.Auth
  alias Barkpark.Auth.ApiToken
  alias Barkpark.Content.Document
  alias Barkpark.Media.Storage.Actor
  alias Barkpark.Media.Storage.SignedUrl
  alias Barkpark.Media.Storage.MediaFile
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  @type level :: :view | :preview | :original | :edit_metadata

  @asset_type "mediaAsset"

  @doc "Visibility from asset content — `public`, `token`, or `private`."
  @spec visibility(Document.t() | nil) :: String.t()
  def visibility(nil), do: "public"

  def visibility(%Document{content: content}) when is_map(content) do
    Map.get(content, "bp_visibility") || "public"
  end

  def visibility(_), do: "public"

  @doc "Watermark profile from rights composite: `none`, `draft`, `editorial`."
  @spec watermark_profile(Document.t() | nil) :: String.t()
  def watermark_profile(nil), do: "none"

  def watermark_profile(%Document{content: content}) when is_map(content) do
    content
    |> Map.get("rights", %{})
    |> Map.get("watermarkProfile", "none")
    |> case do
      "" -> "none"
      v -> v
    end
  end

  def watermark_profile(_), do: "none"

  @doc "Whether the request may access media at the given level."
  @spec allowed?(Plug.Conn.t(), %MediaFile{}, Document.t() | nil, level()) :: boolean()
  def allowed?(conn, file, doc, level) do
    vis = visibility(doc)
    auth = authenticated?(conn)
    signed = signed_for?(conn, file)
    perms = permission_set(conn, doc)

    cond do
      level == :edit_metadata ->
        edit_metadata_allowed?(conn, doc)

      level == :original ->
        "use_original" in perms and delivery_ok?(vis, auth, signed)

      level in [:view, :preview] ->
        "view" in perms and delivery_ok?(vis, auth, signed)

      true ->
        false
    end
  end

  # task-c9fb2c2087dbba4d — the original URL of a WATERMARKED asset.
  #
  # Transforms and named renditions apply the asset's watermark profile, so
  # their bytes are safe to hand to anyone `allowed?/4` admits. The original
  # URL (`/media/files/<path>` with no transform parameters, and the Sanity
  # image and file routes without them) sends the stored bytes, which carry no
  # watermark. Before this check an anonymous reader admitted by a `:media`
  # share, or a `public-read` site token, got those clean bytes for an asset
  # whose owner had set `rights.watermarkProfile`. A media principal
  # (`authenticated?/1`) still gets the original, as before.
  @doc """
  Whether the request may receive the asset's stored bytes WITHOUT a
  watermark. True when the asset has no watermark profile, or when the caller
  is a media principal (`authenticated?/1`). Asked by the original-file
  delivery path after `allowed?/4`; transforms and renditions apply the
  watermark instead and do not ask.
  """
  @spec clean_original_allowed?(Plug.Conn.t(), Document.t() | nil) :: boolean()
  def clean_original_allowed?(conn, doc) do
    watermark_profile(doc) == "none" or authenticated?(conn)
  end

  @doc "WoodWing-style permission list for API responses."
  @spec permissions(Plug.Conn.t(), %MediaFile{}, Document.t() | nil) :: [String.t()]
  def permissions(conn, file, doc) do
    permission_set(conn, doc)
    |> Enum.filter(fn perm ->
      case perm do
        "edit_metadata" -> allowed?(conn, file, doc, :edit_metadata)
        "use_original" -> allowed?(conn, file, doc, :original)
        "view" -> allowed?(conn, file, doc, :view)
        "preview" -> allowed?(conn, file, doc, :preview)
        _ -> true
      end
    end)
  end

  # task-3cae133ab3aca51d — ONE AUTHORITY, TWO SEAMS.
  #
  # `:edit_metadata` was the one `allowed?/4` level that reads NOTHING from the
  # request beyond `.assigns`: no `request_path`, no signed-URL params, not even
  # the `%MediaFile{}`. It is `"edit_metadata" in permission_set(conn, doc)` and
  # nothing else — which is why extracting it is a rename, not a redesign, and
  # why the HTTP arm above delegates here instead of keeping its own copy.
  #
  # WHY IT HAD TO COME OUT. PR #16066 opened `mediaAsset` documents in the
  # Studio editor, so `altText`/`caption` — the exact fields
  # `V1.MediaController.patch_metadata` guards with `:edit_metadata`
  # (`media_controller.ex:561`) — became writable through the DOCUMENT seam
  # (`Fields.save/2` -> `Shared.do_autosave/2` -> `Content.upsert_draft/6`),
  # whose gate is `Caps` `:write` + tenancy. That gate has no notion of a media
  # CHECKOUT lock: nothing in `Caps` reads `checkedOutBy`. So the final `--` arm
  # of `permission_set/2` — the one that strips `edit_metadata` from a non-admin
  # who does not hold the lock — was enforced on the HTTP door and bypassable by
  # opening the same asset in the Studio. MEASURED before this change:
  # `media_asset_edit_metadata_authority_test.exs` wrote alt text as
  # `"s9-not-the-holder"` onto an asset `checkedOutBy: "another-editor"`.
  #
  # #16066 deliberately did not invent a socket-shaped COPY of this rule (a new
  # authority), and this change does not either: the socket calls the same
  # function the conn does. `permission_set/2` reads only `.assigns`, which a
  # `Phoenix.LiveView.Socket` carries in the same shape as a `Plug.Conn` — the
  # contract `authenticated?/1` above already publishes and pins.
  #
  # DEFAULT BEHAVIOUR IS BYTE-IDENTICAL for every HTTP caller: the arm above is
  # the only caller that changed, and it changed from an inlined expression to a
  # call returning that same expression.
  @doc """
  Whether this principal may edit an asset's METADATA — the pure
  `(principal, asset document)` core of `allowed?/4`'s `:edit_metadata` level,
  callable from a `Plug.Conn` and from a `Phoenix.LiveView.Socket` alike.
  """
  @spec edit_metadata_allowed?(
          Plug.Conn.t() | Phoenix.LiveView.Socket.t() | map(),
          Document.t() | nil
        ) :: boolean()
  def edit_metadata_allowed?(principal, doc) do
    "edit_metadata" in permission_set(principal, doc)
  end

  # THE MEDIA MODULE OWNS "WHICH TYPES THIS RULE GOVERNS", NOT THE STUDIO.
  #
  # The Studio write seam is type-agnostic; if it carried its own
  # `type == "mediaAsset"` test, a second copy of the media type name would live
  # in a module that knows nothing about media, and renaming the asset type
  # would silently disarm the gate. Every other media module keys on the same
  # `@asset_type` constant (`Barkpark.Media`, `Media.Storage.Checkout`, …), so
  # this one does too.
  @doc """
  Whether a Studio document write must be REFUSED because the target is a media
  asset whose metadata this principal may not edit.

  `false` for every non-asset type: the media permission set governs media
  assets and nothing else, so a `checkedOutBy` value sitting on some other type
  means nothing here.
  """
  @spec metadata_write_denied?(
          Plug.Conn.t() | Phoenix.LiveView.Socket.t() | map(),
          String.t() | nil,
          Document.t() | nil | term()
        ) :: boolean()
  def metadata_write_denied?(principal, @asset_type, %Document{} = doc) do
    not edit_metadata_allowed?(principal, doc)
  end

  # A missing / not-yet-loaded asset document. `permission_set/2` reads a nil
  # doc as "public, not checked out", so asking it here would answer purely on
  # `authenticated?/1` — a different question from the one this gate exists to
  # ask, and one the Studio principal gate already asked. Refusing to guess is
  # the same choice `checked_out_by/1`'s fallthrough makes.
  def metadata_write_denied?(_principal, @asset_type, _doc), do: false

  def metadata_write_denied?(_principal, _type, _doc), do: false

  defp permission_set(conn, doc) do
    auth = authenticated?(conn)
    checked_out_by = checked_out_by(doc)
    # The SAME actor checkout stamps (`Media.Storage.Actor`, task-36a302b2e981d5e1):
    # an account is "user:<id>" (a legacy email stamp still matches it).
    actor = Actor.of(conn)
    holds? = Actor.holds?(actor, checked_out_by)
    locked_by_other? = checked_out_by not in [nil, ""] and not holds?
    # Only ask workspace admin when another actor holds the checkout lock;
    # otherwise the answer never changes the permission set and would issue
    # an N+1 membership lookup per hit in media search.
    admin = auth and locked_by_other? and admin?(conn)

    base =
      case visibility(doc) do
        "private" when not auth -> []
        _ -> ["view", "preview"]
      end

    base =
      if visibility(doc) in ["public", "token"] or auth do
        base ++ ["use_original"]
      else
        base
      end

    base =
      if auth and (not locked_by_other? or admin) do
        base ++ ["edit_metadata"]
      else
        base
      end

    if locked_by_other? and not admin do
      base -- ["edit_metadata", "use_original"]
    else
      base
    end
    |> Enum.uniq()
  end

  defp delivery_ok?("public", _auth, _signed), do: true
  defp delivery_ok?("token", auth, signed) when auth or signed, do: true
  defp delivery_ok?("token", _, _), do: false
  defp delivery_ok?("private", auth, _) when auth, do: true
  defp delivery_ok?("private", _, _), do: false
  defp delivery_ok?(_, auth, _) when auth, do: true
  defp delivery_ok?(_, _, _), do: false

  defp signed_for?(conn, %MediaFile{id: id}) do
    path = conn.request_path

    SignedUrl.verify?(id, path, SignedUrl.params_from_conn(conn))
  end

  # ONE PRINCIPAL MODEL, matching the write gate's (task-a32e13e37527d261).
  #
  # This used to be api_token PRESENCE alone. The media write gate
  # (`V1.MediaController.require_write/1` + `Plugs.RequireWritePermission`)
  # admits THREE principal kinds — a `share_writer`, an `%ApiToken{}`, and an
  # `%Accounts.User{}` authorised by its workspace membership role — while this
  # module recognised ONE. So the platform said yes and this layer, asking the
  # same question with a narrower principal model, said no: an account-session
  # workspace MEMBER could upload an asset and then collect a 403 PATCHing its
  # metadata, with an error message naming a token they never held. MEASURED at
  # 403 before this change (account_session_media_write_test.exs).
  #
  # A share-edit token needs no arm here: `Auth.create_share_token/5` inserts a
  # real `api_tokens` row, so `:api_token` IS assigned for it.
  #
  # WHY THE ACCOUNT ARM ASKS THE WORKSPACE QUESTION AND NOT MERELY "is a user
  # signed in" (LOAD-BEARING). `:current_user` is set by `OptionalSessionToken`,
  # which on `:shared_media_api` runs BEFORE `RequireShareScope`/
  # `ResolveWorkspace` — and `ResolveWorkspace` returns the conn UNTOUCHED when
  # `share_public` is true (resolve_workspace.ex), with two further non-member
  # admit arms (the Default-workspace public allowance and the grant path). So a
  # signed-in NON-MEMBER can reach this module carrying a `%User{}`. Treating
  # bare presence as authentication would hand that non-member `view` /
  # `use_original` on a `private` asset through a public share link — turning a
  # denial defect into a cross-tenant read. Routing through
  # `Tenancy.Auth.authorize(user, ws_id, :read)` keeps every non-member on
  # exactly today's answer and moves only the genuine member.
  #
  # `:read`, not `:write`, is the parity choice: for a token this predicate is
  # satisfied by ANY token, read-only included, and write authority is enforced
  # upstream by `require_write/1` — never here. Asking `:write` of a user would
  # make the account arm stricter than the token arm it exists to match.
  #
  # PUBLIC (task-f71cab067a90a89d): the Studio LiveView image-picker handler
  # (`StudioLive.Handlers.Media.open_image_picker/2`, since removed with the
  # legacy picker, task-c42545346b93cbb0) needed the SAME principal question
  # to clamp its listing for an anonymous demo visitor, and must not
  # grow a second, narrower answer to it — a local re-derivation is exactly the
  # "one rule, several private copies" defect class this module's own history
  # (the comment above) already warns about. Works unmodified on a
  # `Phoenix.LiveView.Socket` too: both arms below read only `.assigns`, which
  # a socket carries the same shape as a conn.
  #
  # SECOND, INDEPENDENT CALLER FAMILY (task-d55b02001cf589f0), arrived at from
  # the opposite direction and recorded here because the agreement is the
  # evidence: the versioned media READ path asks the same question in two
  # places — `V1.MediaController.render_opts/3` (and its fork in
  # `MediaCollectionsController`) gates URL SIGNING on it, and the anonymous
  # listing clamp gates on it too. Two unrelated changes independently
  # concluded that a local `conn.assigns[:api_token] != nil` would be the
  # divergence the comment above warns about; here it would have refused a
  # signature to the account-session workspace member this arm exists to admit.
  #
  # KEEP THE SOCKET IN THE SPEC. The media-side change originally wrote the
  # narrower `Plug.Conn.t() | map()`, which would have silently retracted the
  # contract the Studio picker relies on. Widen, never narrow, this signature.
  # THE PUBLIC-READ TIER IS NOT A MEDIA PRINCIPAL
  # (`dr-w2-s7-followup-scoped-media-public-read-audit`).
  #
  # This predicate is the ONE seat the whole media READ tier keys on:
  # `V1.MediaController.visibility_clamp_opts/1` and its
  # `MediaCollectionsController` fork decide the listing ceiling with it,
  # `render_opts/3` decides URL SIGNING with it, and `permission_set/2` /
  # `allowed?/4` below decide the single-asset answer with it. Until this
  # change it asked PRESENCE — any `%ApiToken{}` at all — so the `public-read`
  # tier, the browser-shipped site credential that `cloud/sites/deploy.ex`
  # bakes into a built site as `BARKPARK_TOKEN`, was a full media principal:
  #
  #   * `Tenancy.Auth`'s `@read_perms` maps `public-read -> :read`, so the token
  #     clears `ResolveWorkspace`'s membership gate on the scoped media routes;
  #   * `:scoped_api` in `router.ex` mounts no `Plugs.PublicRead` and MUST NOT
  #     (search-template D49 — deny-by-default would 403 the 21 routes riding
  #     it), so nothing upstream clamps the tier;
  #   * so `visibility_clamp_opts/1` returned `[]`, and a `bp_visibility:
  #     "private"` asset was served — rows, `count`, `filename`, `path`, `size`
  #     — to a credential shipped in public site JS. MEASURED before this
  #     change on the listing, search AND show doors:
  #     `test/barkpark/media/scoped_media_public_read_tier_audit_test.exs`.
  #
  # This is the media twin of the fix `DocumentsRetriever` landed for the
  # scoped DOCUMENT search door
  # (`DocumentsRetriever.restrict_anonymous_to_public_types/3`, "KEYED ON THE
  # PERMISSION, NOT ON `principal_type`"), and it is keyed the same way:
  # by MEMBERSHIP in the permission list, never list equality. `TokenController`
  # mints from the allowlist `~w(public-read read)` over a PUBLIC route, so
  # `["public-read", "read"]` is a shape anyone can ask for and a
  # `perms == ["public-read"]` pin would be escapable by construction.
  #
  # ONE OWNER, NOT A FOURTH COPY. The tier test itself is
  # `Content.Schema.bypasses_visibility_gate?/1` (canonical slug
  # `visibility-gate-tier`) — the same predicate behind the anonymous search
  # allowlist, the batch document read and the corpus-graph clamp. A
  # hand-rolled `"public-read" in token.permissions` here is exactly the
  # "one rule, several private copies" defect this module's own history warns
  # about two comments up.
  #
  # WHAT IS DELIBERATELY UNCHANGED:
  #
  #   * PUBLIC assets. `delivery_ok?("public", _, _)` is true regardless, and
  #     `visibility_clamp: :public` is precisely the tier this credential was
  #     minted for — a public-read caller still gets 200s, just the public tier.
  #   * The ACCOUNT arm. `account_member?/1` is untouched, so the
  #     account-session workspace member the arm exists to admit is
  #     byte-identical.
  #   * A token struct carrying no `permissions` LIST keeps today's answer.
  #     Absence of the key is not evidence of the tier (the same reading
  #     `Plugs.PublicRead.public_read_token?/1` takes), and a `nil` there must
  #     not become a `FunctionClauseError` on a delivery path — a crash where a
  #     boolean belongs is the defect the `admin?/1` comment below records.
  #   * `share_view/2`. A resolved SHARE token is its own credential and never
  #     routes through this predicate (see the `render_opts/4` comment in
  #     `MediaCollectionsController`); this change cannot reach it.
  #
  # SIGNING FOLLOWS, AND THAT IS THE POINT, NOT A SIDE EFFECT. With the tier no
  # longer a principal, `render_opts/3` stops honouring `appendRequestSecret`
  # for it, so a public-read caller can no longer mint a `SignedUrl` for a
  # `token`-visibility asset — the "I know an id" -> BYTES escalation
  # `v1_media_anon_read_clamp_test.exs` closed for the anonymous caller and
  # left open for this one.
  @doc """
  Whether the request/socket carries a media-delivery PRINCIPAL — an API token
  OUTSIDE the `public-read` tier (share tokens included:
  `Auth.create_share_token/5` inserts a real `api_tokens` row) or an account
  session whose user is a member of the RESOLVED workspace.

  Authentication, not authorization: `allowed?/4` decides what that someone may
  do. A `public-read` token is a valid token and a workspace member, and is
  still NOT a principal here — it is the public tier by construction, so it
  reads the public tier and nothing else.
  """
  @spec authenticated?(Plug.Conn.t() | Phoenix.LiveView.Socket.t() | map()) :: boolean()
  def authenticated?(conn) do
    token_principal?(conn) or account_member?(conn)
  end

  defp token_principal?(%{assigns: %{api_token: %_{id: _, permissions: perms} = token}})
       when is_list(perms) do
    Barkpark.Content.Schema.bypasses_visibility_gate?(
      Barkpark.Content.CallerContext.from_token(token)
    )
  end

  # A token struct with no `permissions` list (or no `id`) — absence of the key
  # is not evidence of the tier, so it keeps the historical PRESENCE answer.
  defp token_principal?(%{assigns: %{api_token: %_{}}}), do: true

  defp token_principal?(_), do: false

  defp account_member?(%{assigns: assigns}) do
    case {assigns[:current_user], assigns[:current_workspace]} do
      {%User{} = user, %{id: ws_id}} when is_binary(ws_id) ->
        TenancyAuth.authorize(user, ws_id, :read) == :ok

      _ ->
        false
    end
  end

  defp account_member?(_conn), do: false

  # MATCH THE TOKEN FIRST — the tripwire `authenticated?/1` just armed.
  # `Auth.has_permission?/2` is `permission in (token.permissions || [])`, so a
  # nil token RAISES BadMapError instead of answering false: a 500 where a
  # boolean belongs. That was unreachable only because `permission_set/2` guards
  # this call with `auth && admin?(conn)` and `auth` WAS token presence. Now that
  # a token-less account member can make `auth` true, this call is live, and it
  # is paid in the same change (the identical defect was fixed in the
  # controller's `admin?/1` twin).
  #
  # Admin here is per-workspace admin authority, asked with `workspace_admin?/2`
  # — the NARROWER question, which a non-member and an ordinary member both
  # fail. `admin` confers the right to edit metadata through, and force-release,
  # ANOTHER actor's checkout lock; a privilege grant fails CLOSED. A token
  # answers the same question (`token_admin?/2`, #24159).
  defp admin?(conn) do
    case conn.assigns[:api_token] do
      %_{} = token ->
        token_admin?(token, conn.assigns[:current_workspace])

      _ ->
        case {conn.assigns[:current_user], conn.assigns[:current_workspace]} do
          {%User{} = user, %{id: ws_id}} when is_binary(ws_id) ->
            TenancyAuth.workspace_admin?(user, ws_id)

          _ ->
            false
        end
    end
  end

  @doc """
  Whether an API token may override ANOTHER actor's checkout lock in
  `workspace`: force-release it, or edit metadata through it.

  The token's ROLE in the workspace decides, not its global permissions
  (#24159). The membership rule is that the role is the grant, so a
  global-admin token seated as `member` in workspace B is not an admin of B,
  and a token seated `admin` in B is. `Tenancy.Auth.workspace_admin?/2` is the
  same predicate the account-session arm asks.

  A token with no seat in the workspace has no role to read. Only a
  pre-tenancy global token (no home workspace, no owner user) keeps the global
  `admin` permission there; every other unseated token is refused.
  """
  @spec token_admin?(term(), term()) :: boolean()
  def token_admin?(%ApiToken{} = token, %{id: ws_id}) when is_binary(ws_id) do
    case TenancyAuth.membership(token, ws_id) do
      nil -> unseated_global_admin?(token)
      _seat -> TenancyAuth.workspace_admin?(token, ws_id)
    end
  end

  def token_admin?(%ApiToken{} = token, _workspace), do: unseated_global_admin?(token)

  def token_admin?(_token, _workspace), do: false

  defp unseated_global_admin?(%ApiToken{workspace_id: nil, owner_user_id: nil} = token),
    do: Auth.has_permission?(token, "admin")

  defp unseated_global_admin?(_token), do: false

  defp checked_out_by(nil), do: nil

  defp checked_out_by(%Document{content: content}) when is_map(content) do
    Map.get(content, "checkedOutBy")
  end

  defp checked_out_by(_), do: nil
end
