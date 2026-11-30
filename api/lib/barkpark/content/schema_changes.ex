defmodule Barkpark.Content.SchemaChanges do
  @moduledoc """
  Announces a schema write to the Studio sockets that keep the schema table's
  version (`BarkparkWeb.Studio.SchemaWatch`, task-5ebd32518e2aaae4).

  A saved or deleted `schema_definitions` row sends `:schema_catalog_changed`
  on its workspace's topic, or on the shared topic for a shared row
  (`workspace_id` nil). A socket listens to its own workspace's topic and to
  the shared one. The message carries nothing: a listener reads the version
  again itself, so no row, name or dataset crosses a workspace.

  Inside a transaction the message waits for the commit, as a document's
  broadcasts do (`Broadcast.broadcast_after_commit/2`). A write that sends
  nothing (raw SQL, a seed, a rolled-back transaction) is caught by the
  socket's own re-read, at most `SchemaWatch`'s TTL later.
  """

  alias Barkpark.Content.Broadcast
  alias Barkpark.Content.SchemaDefinition

  @prefix "schema_catalog:"
  @shared @prefix <> "shared"

  @doc "The topics a socket in `workspace_id` listens to."
  @spec topics(binary() | nil) :: [String.t()]
  def topics(workspace_id) when is_binary(workspace_id), do: [@shared, @prefix <> workspace_id]
  def topics(_workspace_id), do: [@shared]

  @doc """
  Announce the write in `result` when it saved or deleted a row, and pass
  `result` through, so it can sit in a pipe.
  """
  @spec changed(term()) :: term()
  def changed({:ok, %SchemaDefinition{workspace_id: workspace_id}} = result) do
    # `SchemaBootstrap` writes schemas at boot, before PubSub starts (see
    # `Barkpark.Application.child_specs/5`): no socket is open to hear it,
    # and a broadcast there would raise and stop the boot.
    if Process.whereis(Barkpark.PubSub) do
      topic = if is_binary(workspace_id), do: @prefix <> workspace_id, else: @shared
      Broadcast.broadcast_after_commit(topic, :schema_catalog_changed)
    end

    result
  end

  def changed(result), do: result
end
