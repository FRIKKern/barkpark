defmodule BarkparkCloud.Web.RegistryDetach do
  @moduledoc false

  import Ecto.Query
  import Plug.Conn

  alias BarkparkCloud.{Accounts, Events, Registry, Repo}
  alias BarkparkCloud.Registry.Barkpark
  alias BarkparkCloud.Web.Auth

  def call(conn) do
    conn = Auth.require_platform_operator(conn, [])

    if conn.halted do
      conn
    else
      force_live = fetch_query_params(conn).query_params["force_live"] == "true"

      case detach(conn.path_params["id"], conn.assigns.current_user.id, force_live) do
        {:ok, bp} ->
          Events.broadcast(bp.team_id, "fleet")
          Events.broadcast(bp.team_id, "audit")
          json(conn, 200, %{ok: true, status: "removed"})

        {:error, :not_found} ->
          json(conn, 404, %{error: "not_found"})

        {:error, :live_heartbeat} ->
          json(conn, 409, %{
            error: "live_heartbeat",
            detail:
              "This instance reported a heartbeat in the last 24 hours. Use --force-live to detach it."
          })

        {:error, :job_in_progress} ->
          json(conn, 409, %{error: "job_in_progress"})

        {:error, %Ecto.Changeset{}} ->
          json(conn, 422, %{error: "invalid"})
      end
    end
  end

  defp detach(id, actor_id, force_live) do
    Accounts.audit(
      %{actor_user_id: actor_id, action: "barkpark.deleted"},
      fn ->
        # Hold the row lock through the heartbeat check and audit insert.
        with {:ok, uuid} <- Ecto.UUID.cast(id),
             %Barkpark{} = bp <-
               Repo.one(from(b in Barkpark, where: b.id == ^uuid, lock: "FOR UPDATE")),
             :ok <- check_detach(bp, force_live) do
          Repo.delete(bp)
        else
          {:error, reason} -> {:error, reason}
          _ -> {:error, :not_found}
        end
      end,
      fn bp ->
        %{
          team_id: bp.team_id,
          target_type: "barkpark",
          target_id: bp.id,
          metadata: %{name: bp.name, lane: "registry_only_detach", force_live: force_live}
        }
      end
    )
  end

  defp check_detach(bp, force_live) do
    cutoff = DateTime.add(DateTime.utc_now(), -24 * 60 * 60, :second)

    cond do
      not force_live and not is_nil(bp.last_seen_at) and
          DateTime.compare(bp.last_seen_at, cutoff) == :gt ->
        {:error, :live_heartbeat}

      Registry.active_deprovision_job?(bp.id) or Registry.active_job_blocking_delete?(bp) ->
        {:error, :job_in_progress}

      true ->
        :ok
    end
  end

  defp json(conn, status, body) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(body))
  end
end
