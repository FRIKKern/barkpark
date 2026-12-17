defmodule BarkparkWeb.AccessController do
  @moduledoc """
  JSON API for **airdrop grants** — the `access` capability noun. Wraps
  `Barkpark.Access` for the GRANTOR-driven surface (mint / list / show / revoke)
  and exposes the no-oracle CLAIM for the session/browser path.

  ## Routes & auth

    * `POST   /v1/access`        → `mint/2`   — grantor mints a grant
      (`[:api, :require_token]`; the no-escalation gate lives inside
      `Access.mint/2` — a token can only confer capabilities it holds in the
      body's workspace).
    * `GET    /v1/access`        → `index/2`  — grantor-scoped list for a
      workspace (`?workspace_id=`); the caller must be authorized in it.
    * `GET    /v1/access/:id`    → `show/2`   — grantor-or-workspace-admin read.
    * `DELETE /v1/access/:id`    → `revoke/2` — grantor-or-admin, idempotent.
    * `POST   /v1/access/claim`  → `claim/2`  — the SESSION path
      (`[:user_auth, :require_user]`): an authenticated user binds a grant
      addressed to their email.

  ## Denial shape for `:id`-addressed grants (SECURITY)

  `show/2` and `revoke/2` answer on a THREE-rung ladder, so a grant id the
  caller cannot see is indistinguishable from one that does not exist:

    * grant missing ......................................... 404 `not_found`
    * grant exists, caller not authorized in its workspace
      AT ALL (a FOREIGN tenant) ............................. 404 `not_found`
    * grant exists, caller may read the workspace but is
      neither grantor nor admin (IN-TENANT) ................. 403 `forbidden`

  The two 404 rungs return through the SAME `not_found/1`, so they are
  byte-identical by construction. Before this, a foreign-tenant id answered
  403 while a missing one answered 404 — an existence oracle letting one
  tenant enumerate another's opaque grant ids, and the one genuine
  counter-example to the denial-shape law stated in
  `BarkparkWeb.ShareLinkController`'s moduledoc. The in-tenant 403 is
  deliberately KEPT: it is a real authorization signal about a grant the
  caller can already see.

  KNOWN REMAINING EXPOSURE (not closed here): the LiveView twin
  `BarkparkWeb.Studio.StudioLive.Handlers.AccessPanel.access_revoke/2` branches
  `{:error, :forbidden}` (an inline error) apart from `{:error, :not_found}` (a
  "no longer active" flash) off the same `Access.revoke/2` result, so the same
  distinction survives there. It is a narrower surface — an authenticated
  Studio session driving a crafted `phx` event rather than an open HTTP verb —
  and lives outside this file. Closing it means giving that handler the same
  three-rung ladder.

  ## Malformed `workspace_id` → 403, not a crash (CONTRACT)

  A non-UUID `workspace_id` on `GET /v1/access?workspace_id=` or in the
  `POST /v1/access` mint body once bound a non-UUID string to a `:binary_id`
  column and raised `Ecto.Query.CastError`. `Barkpark.Tenancy.Auth.authorize/3`
  is now TOTAL for malformed ids (totality inherited from its `membership/2`
  seam), so both endpoints answer **403 `forbidden`** — the same answer a
  well-formed but unauthorized or nonexistent `workspace_id` gets. Clients that
  keyed on the old crash status must treat it as a denial.

  403 is deliberate rather than a 422 "malformed" body: splitting malformed
  from unauthorized would re-open the very information channel the ladder above
  closes. Every unusable `workspace_id` — malformed, nonexistent, or merely not
  yours — answers alike. `index/2` authorizing without first resolving the
  workspace is the SAME accepted shape, not an oversight.

  ## Grants confer READ or WRITE only — `admin` is NOT mintable (RULING)

  `POST /v1/access` refuses a mint whose `capabilities` contain anything
  outside `~w(read write)` with a **422 `unprocessable`**, BEFORE
  `Access.mint/2` runs. The Studio picker already surfaced only read/write
  (`@surfaced_caps` in `Handlers.Airdrop`); the server now matches it.

  THE RULING (lead-security, 2026-09-02), verbatim:

  > NARROW. POST /v1/access mints grants for non-operators; an "admin"
  > capability grant is a third spelling of admin authority beside the
  > membership role and the token permission bit, and today (see
  > task-c7e2b87f1bbca815 and the live PAT escalation in
  > felix-w24-bl-pat-admin-mint-seam) the repo is paying for every place
  > `admin` is spelled without a workspace. The Studio picker already surfaces
  > only read/write (@surfaced_caps in handlers/airdrop.ex); the server must
  > match it. Reason for choosing narrow over "document as intentional": the
  > admin arm is admitted by Tenancy.Auth.authorize/3 via
  > %CallerContext{grants} while Caps.derive denies it — a three-oracle
  > divergence that is only safe because no ctx-typed admin call site exists
  > yet (the row's parity-table pin). Removing the mintable admin grant removes
  > the cell instead of guarding it.

  The refusal is deliberately at the HTTP EDGE, not in
  `Barkpark.Access.Grant`'s `@capabilities`: the schema still accepts `admin`
  so an existing stored grant keeps its meaning and `Access.validate/3` keeps
  one vocabulary. The edge is the only PRODUCER of new grants that takes
  client-supplied capabilities, so closing it closes the mint. If a ctx-typed
  admin call site is ever added, revisit this ruling first — the parity table
  in `test/barkpark_web/live/studio/caps_authorization_parity_test.exs` is the
  pin that keeps the divergence declared.

  422 rather than the no-escalation 403 is intentional: this is a
  MALFORMED-REQUEST answer about a vocabulary that is public (the same answer
  every caller gets, holder or not), so it opens no authorization oracle. The
  403 no-escalation gate inside `Access.mint/2` is untouched and still governs
  read/write.

  ## Field hygiene (SECURITY)

  Every grant rendered to JSON is field-WHITELISTED by `render_grant/1`; the
  raw-secret `link_token_hash` is NEVER emitted (nor is the raw token, except
  the one-time mint response where `Access.mint/2` returns it). The
  token-existence oracle `Access.lookup_by_token/1` is NEVER a verb.

  ## No-oracle claim

  `claim/2` funnels wrong-account / expired / revoked / used / nonexistent
  through ONE byte-identical JSON error via the SHARED `Access.ClaimFlow` — the
  same decision `BarkparkWeb.GrantController` (the browser flow) runs, so there
  is exactly one no-oracle contract, never re-improvised here.
  """
  use BarkparkWeb, :controller

  alias Barkpark.Access
  alias Barkpark.Access.ClaimFlow
  alias Barkpark.Accounts.User
  alias Barkpark.Auth.ApiToken
  alias Barkpark.Tenancy.Auth
  alias BarkparkWeb.ErrorResponse

  # The ONLY grant fields ever serialized. `link_token_hash` (raw-secret hash) is
  # absent BY CONSTRUCTION — a new schema field is invisible until added here.
  @public_fields ~w(id grantor_id grantee_email grantee_user_id workspace_id
                     project_id dataset type doc_id capabilities single_use
                     expires_at claimed_at revoked_at inserted_at updated_at)a

  # Mint accepts only these from the request body. Whitelisting the INPUT blocks
  # mass-assignment of grantee_user_id / claimed_at / revoked_at (grantor_id and
  # link_token_hash are set server-side by Access.mint/2 regardless).
  @mint_fields ~w(grantee_email workspace_id project_id dataset type doc_id
                  capabilities single_use expires_at)

  # The ONLY capabilities a mint may CONFER — see the RULING in the moduledoc.
  # `Barkpark.Access.Grant`'s @capabilities still knows `admin` (stored grants
  # keep their meaning); this list is what a CLIENT may ask for.
  @mintable_capabilities ~w(read write)

  # ── mint ──────────────────────────────────────────────────────────────────

  def mint(conn, params) do
    principal = conn.assigns[:api_token]
    attrs = Map.take(params, @mint_fields)

    case narrow_capabilities(attrs) do
      :ok ->
        do_mint(conn, principal, attrs)

      {:error, bad} ->
        unprocessable(
          conn,
          "capabilities may only be read or write; unsupported: " <>
            Enum.map_join(bad, ", ", &inspect/1)
        )
    end
  end

  # Refuse a mint that asks for anything outside @mintable_capabilities BEFORE
  # `Access.mint/2` ever runs, so no grant row is written. A non-list (or absent)
  # `capabilities` is left alone — `Access.mint/2` already fails it closed, and
  # answering here would only duplicate that decision.
  defp narrow_capabilities(%{"capabilities" => caps}) when is_list(caps) do
    case Enum.reject(caps, &(is_binary(&1) and &1 in @mintable_capabilities)) do
      [] -> :ok
      bad -> {:error, bad}
    end
  end

  defp narrow_capabilities(_attrs), do: :ok

  defp do_mint(conn, principal, attrs) do
    case Access.mint(principal, attrs) do
      {:ok, %{grant: grant, token: raw}} ->
        conn
        |> put_status(:created)
        |> json(%{grant: render_grant(grant), token: raw})

      # The two arms of the no-escalation gate are reported APART. A grantor that
      # is not a member of the body's workspace hears so — telling it
      # "capabilities you do not hold" pointed it at a permission change when
      # what it needed was an invitation, and a grantor holding `admin` cannot
      # fail the capability arm at all. Both arms stay 403; only the sentence
      # differs, so no existence oracle is opened.
      {:error, :not_a_member} ->
        forbidden(
          conn,
          "you are not a member of that workspace, so you cannot mint a grant in it"
        )

      {:error, :forbidden} ->
        forbidden(conn, "you cannot mint a grant conferring capabilities you do not hold")

      {:error, :dataset_binding} ->
        ErrorResponse.emit(conn, {:error, :dataset_binding})

      {:error, %Ecto.Changeset{} = changeset} ->
        unprocessable(conn, changeset_message(changeset))
    end
  end

  # ── index (grantor-scoped list) ─────────────────────────────────────────────

  def index(conn, params) do
    principal = conn.assigns[:api_token]

    with workspace_id when is_binary(workspace_id) <- index_workspace_id(params, principal),
         :ok <- Auth.authorize(principal, workspace_id, :read) do
      grants = Access.list_grants_for_workspace(workspace_id)
      json(conn, %{grants: Enum.map(grants, &render_grant/1)})
    else
      :missing ->
        unprocessable(
          conn,
          "workspace_id is required: this token is not bound to one workspace and is a member of none or several, so pass workspace_id"
        )

      _ ->
        forbidden(conn, "you are not authorized in that workspace")
    end
  end

  # task-1640b4d8feff6ae8: `bp access ls` with no flag. An absent workspace_id
  # defaults to the token's bound workspace, else to its only membership. Two or
  # more memberships stay a 422: picking one would be a guess. The default is
  # authorized like an explicit id, so it can never widen what a caller sees.
  defp index_workspace_id(params, _principal) when is_map_key(params, "workspace_id"),
    do: fetch_workspace_id(params)

  defp index_workspace_id(_params, principal) do
    case principal do
      %ApiToken{workspace_id: ws} when is_binary(ws) and ws != "" -> ws
      _ -> sole_workspace_id(principal)
    end
  end

  defp sole_workspace_id(principal) do
    case Auth.list_workspaces_for(principal) do
      [%{id: ws}] -> ws
      _ -> :missing
    end
  end

  # ── show (grantor-or-admin) ─────────────────────────────────────────────────

  def show(conn, %{"id" => id}) do
    principal = conn.assigns[:api_token]

    case Access.get_grant(id) do
      nil ->
        not_found(conn)

      %Access.Grant{} = grant ->
        if authorized_manager?(principal, grant) do
          json(conn, %{grant: render_grant(grant)})
        else
          deny_visible_or_missing(
            conn,
            principal,
            grant,
            "only the grantor or a workspace admin may read this grant"
          )
        end
    end
  end

  # ── revoke (grantor-or-admin, idempotent) ───────────────────────────────────

  # ANCHORED DELETE/REVOKE ROW — EDITING THIS BODY REDS A GATE IN scripts/.
  # This action is a NARROW row in @exclusion_anchors
  # (scripts/pds-elixir-receipt-census.exs). Any edit inside these clauses, a
  # `mix format` reflow included, moves its def fingerprint and fails
  # EXCLUSION-ANCHORS-FRESH. Re-derive IN THE SAME COMMIT, READING the three
  # values out of the STDOUT of
  #   elixir scripts/pds-elixir-receipt-census.exs --exclusion-keys
  # and never typing them from a log. Editing that register is a DECLARED
  # allowed cross-fence edit for the lane that moved it — the ruling, its
  # limits and the steps: docs/ops/exclusion-anchor-rederive.md
  def revoke(conn, %{"id" => id}) do
    principal = conn.assigns[:api_token]

    case Access.revoke(id, principal) do
      {:ok, grant} ->
        json(conn, %{grant: render_grant(grant)})

      {:error, :not_found} ->
        not_found(conn)

      {:error, :forbidden} ->
        # Re-resolve to pick WHICH denial. `Access.revoke/2` collapses "foreign
        # tenant" and "in-tenant non-manager" into one `:forbidden`; the ladder
        # in the moduledoc needs them apart, and only the grant's workspace can
        # tell them apart.
        case Access.get_grant(id) do
          %Access.Grant{} = grant ->
            deny_visible_or_missing(
              conn,
              principal,
              grant,
              "only the grantor or a workspace admin may revoke"
            )

          nil ->
            not_found(conn)
        end
    end
  end

  # ── claim (session path, no-oracle) ─────────────────────────────────────────

  def claim(conn, %{"token" => token}) when is_binary(token) do
    conn = no_store(conn)

    case conn.assigns[:current_user] do
      %User{} = user ->
        case ClaimFlow.resolve(token, user) do
          {:ok, grant} -> json(conn, %{grant: render_grant(grant)})
          :invalid -> invalid_grant(conn)
        end

      _ ->
        # The session pipeline gates this route, so this is defensive only.
        invalid_grant(conn)
    end
  end

  def claim(conn, _params), do: conn |> no_store() |> invalid_grant()

  # ── mine (grantee's own active grants) ──────────────────────────────────────

  # List the ACTIVE grants bound to the authenticated grantee. `:current_user`
  # is resolved by the `:access_principal` pipeline from EITHER a login session
  # OR an OWNED api_token, so this lights up the terminal `bp access mine`. Each
  # grant is field-WHITELISTED by render_grant/1 (never link_token_hash).
  def mine(conn, _params) do
    conn = no_store(conn)

    case conn.assigns[:current_user] do
      %User{id: user_id} ->
        grants = Access.list_active_grants_for_grantee(user_id)
        json(conn, %{grants: Enum.map(grants, &render_grant/1)})

      _ ->
        # The :access_principal pipeline gates this route, so this is defensive.
        invalid_grant(conn)
    end
  end

  # ── internals ───────────────────────────────────────────────────────────────

  defp render_grant(%Access.Grant{} = grant) do
    grant
    |> Map.from_struct()
    |> Map.take(@public_fields)
  end

  # The ONE denial decision for an `:id`-addressed grant the caller may not
  # manage — see the "Denial shape" moduledoc section for the ladder. A caller
  # that cannot even `:read` the grant's workspace is a FOREIGN tenant and must
  # get the missing-grant answer verbatim; anyone who can see the workspace
  # keeps the real 403. Both callers of this route through `not_found/1`, so
  # the foreign and missing responses cannot drift apart.
  defp deny_visible_or_missing(conn, principal, %Access.Grant{} = grant, message) do
    if Auth.authorize(principal, grant.workspace_id, :read) == :ok do
      forbidden(conn, message)
    else
      not_found(conn)
    end
  end

  # Grantor-or-workspace-admin — the same authority Access.revoke enforces.
  # A FORMER grantor (seat gone) is no longer a manager (owner ruling #2).
  defp authorized_manager?(principal, %Access.Grant{} = grant) do
    (principal_matches?(principal, grant.grantor_id) and
       Auth.authorize(principal, grant.workspace_id, :read) == :ok) or
      Auth.authorize(principal, grant.workspace_id, :admin) == :ok
  end

  defp principal_matches?(%User{id: id}, grantor_id), do: id == grantor_id
  defp principal_matches?(%ApiToken{id: id}, grantor_id), do: id == grantor_id
  defp principal_matches?(_, _), do: false

  defp fetch_workspace_id(%{"workspace_id" => id}) when is_binary(id) and id != "", do: id
  defp fetch_workspace_id(_), do: :missing

  # The single no-oracle failure — byte-identical for every claim failure kind.
  defp invalid_grant(conn) do
    conn
    |> ErrorResponse.emit_fields(:unprocessable_entity, %{
      code: "invalid_grant",
      message: "This access link is invalid or has expired."
    })
  end

  defp forbidden(conn, message) do
    conn
    |> ErrorResponse.emit_fields(:forbidden, %{code: "forbidden", message: message})
  end

  defp not_found(conn) do
    conn
    |> ErrorResponse.emit_fields(:not_found, %{code: "not_found", message: "grant not found"})
  end

  defp unprocessable(conn, message) do
    conn
    |> ErrorResponse.emit_fields(:unprocessable_entity, %{code: "unprocessable", message: message})
  end

  defp changeset_message(%Ecto.Changeset{} = changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {msg, opts} ->
      Enum.reduce(opts, msg, fn {k, v}, acc ->
        String.replace(acc, "%{#{k}}", to_string(v))
      end)
    end)
    |> Enum.map_join("; ", fn {field, msgs} -> "#{field} #{Enum.join(msgs, ", ")}" end)
  end

  defp no_store(conn) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header("referrer-policy", "no-referrer")
  end

  # A dataset-bound admin token revoking another principal's grant: observed or
  # refused (`DatasetBoundAdminWrites`). Declared at the end so no line above
  # moves. The mint is not gated: `Access.mint/2` confines a bound token's grant
  # to its own dataset.
  plug(
    BarkparkWeb.Plugs.DatasetBoundAdminWrites,
    [surface: "members_write", workspace_from: :grant] when action in [:revoke]
  )
end
