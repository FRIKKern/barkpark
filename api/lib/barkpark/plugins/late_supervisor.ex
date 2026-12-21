defmodule Barkpark.Plugins.LateSupervisor do
  @moduledoc """
  The LATE plugin worker tier: the child specs plugins return from
  `register_late_workers/1`, collected by
  `Barkpark.Plugins.Registry.collect_workers(%{phase: :late})`.

  `Barkpark.Application` places it right before `BarkparkWeb.Endpoint`: after
  write admission, Oban, PubSub, Presence and the task supervisors. OTP stops
  children in reverse start order, so this tier stops right after the Endpoint,
  while everything a worker writes through on its way down is still up. A worker
  whose `terminate/2` persists or broadcasts belongs here, not under
  `Barkpark.Plugins.Supervisor`, which starts before Oban and so stops after
  the write door and PubSub are gone.

  Same blast-radius wall and restart budget as `Barkpark.Plugins.Supervisor`.
  With no late workers it idles with zero children.
  """
  use Supervisor

  @doc "Start the late plugin tier with `plugin_children` (possibly empty)."
  @spec start_link([Supervisor.child_spec() | {module(), term()} | module()]) ::
          Supervisor.on_start()
  def start_link(plugin_children) when is_list(plugin_children) do
    Supervisor.start_link(__MODULE__, plugin_children, name: __MODULE__)
  end

  @impl true
  def init(plugin_children) do
    Supervisor.init(plugin_children,
      strategy: :one_for_one,
      max_restarts: 5,
      max_seconds: 10
    )
  end
end
