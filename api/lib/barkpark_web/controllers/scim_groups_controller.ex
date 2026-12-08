defmodule BarkparkWeb.ScimGroupsController do
  @moduledoc """
  SCIM 2.0 `/scim/v2/Groups` (era-w4-scim-groups; conformance hardening
  era-w8-scim-conformance). A group maps to a Barkpark role (`role`, defaulting
  to `displayName`); adding a user to the group grants that role in the org's
  workspaces, removing them reverts it. Org-scoped via `RequireScimToken`. Every
  membership change is audited. Wire shapes (ListResponse paging, `displayName`
  filter, resource `meta`/ETag, error `scimType`) render through
  `BarkparkWeb.ScimResponse`; every mutation routes through `Barkpark.Scim`.
  """
  use BarkparkWeb, :controller

  alias Barkpark.Scim
  alias BarkparkWeb.ScimPatch
  alias BarkparkWeb.ScimResponse

  @group_schema "urn:ietf:params:scim:schemas:core:2.0:Group"

  # Barkpark extension schema (RFC 7643 §3.3): a member value the write could
  # not resolve to anybody in this organization is reported here rather than
  # dropped. Directory sync is eventually consistent — an IdP legitimately
  # pushes a group's members before the users' own provisioning POSTs land — so
  # an unresolvable member is answered as a PARTIAL success the IdP can
  # reconcile, never as a 2xx that silently claims a grant that never happened.
  @ext_schema "urn:barkpark:params:scim:schemas:extension:2.0:Group"

  # POST /scim/v2/Groups
  def create(conn, params) do
    org = conn.assigns.scim_org

    with :ok <- member_total_within_bound(params["members"]) do
      do_create(conn, org, params)
    else
      {:error, scim_type, detail} -> ScimResponse.error(conn, 400, detail, scim_type)
    end
  end

  defp do_create(conn, org, params) do
    result =
      Scim.group_transaction(org, fn scope ->
        with {:ok, group} <- Scim.create_group(scope, params),
             %{unmatched: unmatched} <- apply_members(scope, group, member_ids(params["members"])) do
          {:ok, {group, Scim.group_member_ids(scope, group), unmatched}}
        end
      end)

    case result do
      {:ok, {group, members, unmatched}} ->
        conn
        |> ScimResponse.with_etag(ScimResponse.version(group.updated_at))
        |> put_status(201)
        |> json(render_group(conn, group, members, unmatched))

      {:error, reason} when reason in [:invalid_role, :rollback] ->
        invalid_role_error(conn)

      {:error, :unknown_role} ->
        ScimResponse.error(
          conn,
          400,
          "the mapped role does not exist in this organization",
          "invalidValue"
        )

      {:error, :missing_display_name} ->
        ScimResponse.error(conn, 400, "displayName is required", "invalidValue")

      {:error, %Ecto.Changeset{} = cs} ->
        changeset_error(conn, cs)

      {:error, _} ->
        ScimResponse.error(conn, 400, "could not create group", "invalidValue")
    end
  end

  # GET /scim/v2/Groups/:id
  def show(conn, %{"id" => id}) do
    case Scim.get_org_group(conn.assigns.scim_org, id) do
      nil ->
        ScimResponse.error(conn, 404, "group not found in this organization")

      group ->
        conn
        |> ScimResponse.with_etag(ScimResponse.version(group.updated_at))
        |> json(
          render_group(conn, group, Scim.group_member_ids(conn.assigns.scim_org, group), [])
        )
    end
  end

  # GET /scim/v2/Groups?filter=displayName eq "x"&startIndex=1&count=50
  def index(conn, params) do
    {start_index, count} = ScimResponse.paging(params)
    display_name = parse_display_name_filter(params["filter"])

    {total, groups} =
      Scim.list_org_groups(conn.assigns.scim_org,
        filter: display_name,
        start_index: start_index,
        count: count
      )

    # `members` on a LIST costs one membership query for the whole page, not one
    # per group: the page's roles are resolved together and each role's holders
    # fan out to every group carrying it (two groups may map to the same role).
    by_role =
      Scim.group_member_ids_by_role(
        conn.assigns.scim_org,
        groups |> Enum.map(& &1.role_name) |> Enum.uniq()
      )

    resources =
      Enum.map(
        groups,
        &render_group(conn, &1, Map.get(by_role, &1.role_name, MapSet.new()), [])
      )

    json(conn, ScimResponse.list_response(resources, total, start_index))
  end

  # PATCH /scim/v2/Groups/:id — add/remove members, or replace the resource.
  #
  # Two shapes now, where only the first used to be read: path-keyed
  # `{"op":"add","path":"members","value":[…]}` operations, and Azure AD's
  # PATH-LESS `{"op":"replace","value":{"displayName":…,"members":[…]}}` — the
  # whole resource pushed through PATCH (RFC 7644 §3.5.2.3). The path-less form
  # matched no `path == "members"` filter, so it fell out of `member_ops/1` and
  # the request answered `200` with the group's UNCHANGED name and membership:
  # a rename or a full membership reconcile the IdP believed had landed.
  def update(conn, %{"id" => id} = params) do
    org = conn.assigns.scim_org

    # Body shape is judged BEFORE the group is read or written, so a refused
    # PATCH leaves no partial write behind.
    with {:ok, patch} <- ScimPatch.classify(params),
         :ok <- ScimPatch.check_member_total(patch_member_total(patch)) do
      apply_patch(conn, org, id, patch)
    else
      {:error, scim_type, detail} -> ScimResponse.error(conn, 400, detail, scim_type)
    end
  end

  defp apply_patch(conn, org, id, patch) do
    result =
      Scim.group_transaction(org, fn scope ->
        with %Scim.Group{} = group <- Scim.get_org_group(org, id),
             :ok <- ScimResponse.if_match(conn, ScimResponse.version(group.updated_at)),
             {:ok, group, unmatched_whole} <- whole_resource(scope, group, patch.whole_resource),
             unmatched_ops when is_list(unmatched_ops) <-
               member_ops_outcome(scope, group, patch.ops) do
          members = Scim.group_member_ids(scope, group)
          {:ok, {group, members, Enum.uniq(unmatched_whole ++ unmatched_ops)}}
        else
          nil -> {:error, :not_found}
          :precondition_failed -> {:error, :precondition_failed}
          {:error, _} = error -> error
        end
      end)

    case result do
      {:ok, {group, members, unmatched}} ->
        conn
        |> ScimResponse.with_etag(ScimResponse.version(group.updated_at))
        |> json(render_group(conn, group, members, unmatched))

      {:error, :not_found} ->
        ScimResponse.error(conn, 404, "group not found in this organization")

      {:error, :precondition_failed} ->
        ScimResponse.error(conn, 412, "resource version mismatch (If-Match)")

      {:error, reason} when reason in [:invalid_role, :rollback] ->
        invalid_role_error(conn)

      {:error, %Ecto.Changeset{} = cs} ->
        changeset_error(conn, cs)
    end
  end

  defp whole_resource(_scope, group, nil), do: {:ok, group, []}

  defp whole_resource(scope, group, attrs) do
    with {:ok, updated} <- Scim.update_group(scope.organization, group, attrs) do
      # A path-less replace only reconciles members when it names that field.
      case Map.fetch(attrs, "members") do
        :error ->
          {:ok, updated, []}

        {:ok, members} ->
          with {:ok, %{unmatched: unmatched}} <-
                 Scim.replace_group_members(scope, updated, member_ids(members)) do
            {:ok, updated, unmatched}
          end
      end
    end
  end

  # Collect unmatched IDs for the receipt and stop if the roster refuses a change.
  defp member_ops_outcome(scope, group, ops) do
    Enum.reduce_while(member_ops(ops), [], fn {op, uid}, miss ->
      result =
        case op do
          :add -> Scim.add_group_member(scope, group, uid)
          :remove -> Scim.remove_group_member(scope, group, uid)
        end

      case result do
        {:ok, _n} -> {:cont, miss}
        {:error, :no_membership} -> {:cont, miss ++ [uid]}
        {:error, :invalid_role} -> {:halt, {:error, :invalid_role}}
      end
    end)
  end

  # PUT /scim/v2/Groups/:id — full replace (displayName + members set).
  def replace(conn, %{"id" => id} = params) do
    org = conn.assigns.scim_org

    with :ok <- member_total_within_bound(params["members"]) do
      do_replace(conn, org, id, params)
    else
      {:error, scim_type, detail} -> ScimResponse.error(conn, 400, detail, scim_type)
    end
  end

  defp do_replace(conn, org, id, params) do
    result =
      Scim.group_transaction(org, fn scope ->
        with %Scim.Group{} = group <- Scim.get_org_group(org, id),
             :ok <- ScimResponse.if_match(conn, ScimResponse.version(group.updated_at)),
             {:ok, updated} <- Scim.update_group(org, group, params),
             {:ok, %{unmatched: unmatched}} <-
               Scim.replace_group_members(scope, updated, member_ids(params["members"])) do
          {:ok, {updated, Scim.group_member_ids(scope, updated), unmatched}}
        else
          nil -> {:error, :not_found}
          :precondition_failed -> {:error, :precondition_failed}
          {:error, _} = error -> error
        end
      end)

    case result do
      {:ok, {updated, members, unmatched}} ->
        conn
        |> ScimResponse.with_etag(ScimResponse.version(updated.updated_at))
        |> json(render_group(conn, updated, members, unmatched))

      {:error, :not_found} ->
        ScimResponse.error(conn, 404, "group not found in this organization")

      {:error, :precondition_failed} ->
        ScimResponse.error(conn, 412, "resource version mismatch (If-Match)")

      {:error, reason} when reason in [:invalid_role, :rollback] ->
        invalid_role_error(conn)

      {:error, %Ecto.Changeset{} = cs} ->
        changeset_error(conn, cs)
    end
  end

  # DELETE /scim/v2/Groups/:id
  def delete(conn, %{"id" => id}) do
    org = conn.assigns.scim_org

    case Scim.get_org_group(org, id) do
      nil ->
        ScimResponse.error(conn, 404, "group not found in this organization")

      group ->
        with_precondition(conn, group, fn conn ->
          # 204 is a claim about the stored row, so it is answered over the
          # delete's own outcome — never over a discarded count. A bare
          # `{:ok, _} =` would be vacuous here: `{:ok, 0}` matches it, which is
          # exactly the "removed nothing" case 204 must not cover (PDS-D523).
          case Scim.delete_group(org, group) do
            {:ok, _n} ->
              send_resp(conn, 204, "")

            # The row is gone (or never belonged to this org) between the
            # org-scoped read above and this write — same answer the read
            # itself gives for an id this org cannot see.
            {:error, :not_found} ->
              ScimResponse.error(conn, 404, "group not found in this organization")
          end
        end)
    end
  end

  # ── helpers ────────────────────────────────────────────────────────────────

  # Collect unmatched IDs for the receipt and stop if the roster refuses a grant.
  defp apply_members(scope, group, ids) do
    Enum.reduce_while(ids, %{granted: 0, unmatched: []}, fn id, acc ->
      case Scim.add_group_member(scope, group, id) do
        {:ok, _n} -> {:cont, %{acc | granted: acc.granted + 1}}
        {:error, :no_membership} -> {:cont, %{acc | unmatched: acc.unmatched ++ [id]}}
        {:error, :invalid_role} -> {:halt, {:error, :invalid_role}}
      end
    end)
  end

  # The roster refused the mapped role in a workspace. A group's role can
  # fail workspace validation or leave the workspace without an owner.
  defp invalid_role_error(conn) do
    ScimResponse.error(
      conn,
      400,
      "the mapped role could not be applied to this organization's workspaces; no memberships were changed",
      "invalidValue"
    )
  end

  # The `members` ceiling, applied to whatever a request actually walks.
  #
  # POST and PUT carry ONE top-level array; a PATCH can carry the same ids in
  # two places at once — a path-less whole-resource replace's `members`, and any
  # number of path-keyed member operations — and every one of them reaches
  # `member_ids/1` and then one `Scim.add_group_member/3` per id. So the PATCH
  # bound is on the SUM: a per-operation bound is defeated by splitting one
  # over-long list across two operations, which buys the caller the entire cost
  # the bound exists to refuse.
  defp member_total_within_bound(members),
    do: ScimPatch.check_member_total(ScimPatch.member_count(members))

  # Only operations the member reader will actually walk are counted, so the
  # number in the refusal is the number of member resolutions the request asked
  # for — `member_ops/1` keeps exactly the `path == "members"` operations, and
  # this mirrors that filter rather than restating a looser one.
  defp patch_member_total(patch) do
    whole =
      case patch.whole_resource do
        %{} = attrs -> ScimPatch.member_count(Map.get(attrs, "members"))
        _ -> 0
      end

    Enum.reduce(patch.ops, whole, fn op, n ->
      if is_map(op) and String.downcase(to_string(op["path"] || "")) == "members" do
        n + ScimPatch.member_count(op["value"])
      else
        n
      end
    end)
  end

  defp member_ids(nil), do: []

  # `is_list` proves the CONTAINER, never the ELEMENTS: `&1["value"]` is
  # `Access.get/3`, which has clauses only for map/keyword-list/nil, so a scalar
  # element (`["u1"]`, `[123]`) raises FunctionClauseError BEFORE the is_binary
  # filter below can drop it. Drop non-maps first — same outcome the is_binary
  # filter already gives a `{"value": 123}` member, and a no-op on legal bodies.
  defp member_ids(members) when is_list(members),
    do: members |> Enum.filter(&is_map/1) |> Enum.map(& &1["value"]) |> Enum.filter(&is_binary/1)

  defp member_ids(_), do: []

  # SCIM PATCH member Operations → [{:add|:remove, user_id}, …].
  defp member_ops(nil), do: []

  defp member_ops(ops) when is_list(ops) do
    ops
    # A scalar Operation would raise in `Access.get/3` on `&1["path"]`; drop it.
    |> Enum.filter(&is_map/1)
    |> Enum.filter(&(String.downcase(to_string(&1["path"] || "")) == "members"))
    |> Enum.flat_map(fn op ->
      action = if String.downcase(to_string(op["op"] || "")) == "remove", do: :remove, else: :add
      op["value"] |> member_ids() |> Enum.map(&{action, &1})
    end)
  end

  defp member_ops(_), do: []

  # filter=displayName eq "Admins"
  defp parse_display_name_filter(nil), do: nil

  defp parse_display_name_filter(filter) when is_binary(filter) do
    case Regex.run(~r/displayName\s+eq\s+"([^"]+)"/i, filter) do
      [_, name] -> name
      _ -> nil
    end
  end

  # Catch-all: a list param (`?filter[]=x` → Plug parses to `["x"]`) or any other
  # non-scalar falls back to no-filter instead of raising FunctionClauseError → 500.
  defp parse_display_name_filter(_), do: nil

  # Single-resource render: `members` is read back from STORED rows, so a
  # member id that named nobody is absent from the receipt instead of being
  # echoed back from the request, and the unresolvable ids are named outright
  # under the extension schema. LIST responses render through this same arity —
  # `members` is present on every Resource — because this server advertises
  # `members` with `"returned" => "default"` in its own /scim/v2/Schemas
  # document and supports no `attributes`/`excludedAttributes` parameter
  # anywhere, so a client cannot ask for the omission and the server never
  # declared `"returned": "request"` (RFC 7643 §7) either. Omitting it was not
  # attribute exclusion; it was the receipt disagreeing with the schema the
  # same server publishes.
  defp render_group(conn, group, members, unmatched) do
    rendered =
      Map.put(
        render_group(conn, group),
        "members",
        members
        |> Enum.sort()
        |> Enum.map(
          &%{"value" => &1, "$ref" => ScimResponse.location(conn, "Users", &1), "type" => "User"}
        )
      )

    case unmatched do
      [] ->
        rendered

      ids ->
        rendered
        |> Map.put("schemas", [@group_schema, @ext_schema])
        |> Map.put(@ext_schema, %{"unmatchedMembers" => ids})
    end
  end

  defp render_group(conn, group) do
    %{
      "schemas" => [@group_schema],
      "id" => group.id,
      "displayName" => group.display_name,
      "meta" =>
        ScimResponse.meta(
          "Group",
          ScimResponse.location(conn, "Groups", group.id),
          group.inserted_at,
          group.updated_at
        )
    }
  end

  # Guard a mutation behind the resource's current ETag (RFC 7644 §3.14): an
  # absent If-Match proceeds; a stale one → 412 Precondition Failed.
  defp with_precondition(conn, group, fun) do
    case ScimResponse.if_match(conn, ScimResponse.version(group.updated_at)) do
      :ok ->
        fun.(conn)

      :precondition_failed ->
        ScimResponse.error(conn, 412, "resource version mismatch (If-Match)")
    end
  end

  # A display_name unique-constraint violation → 409 uniqueness; anything else
  # → 400 invalidValue.
  defp changeset_error(conn, %Ecto.Changeset{errors: errors}) do
    if Enum.any?(errors, fn {field, _} -> field == :display_name end) do
      ScimResponse.error(conn, 409, "a group with that displayName already exists", "uniqueness")
    else
      ScimResponse.error(conn, 400, "could not save group", "invalidValue")
    end
  end
end
