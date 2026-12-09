defmodule Barkpark.RefusePublish do
  @moduledoc false

  def run(fun), do: Barkpark.PluginEnv.run_with([__MODULE__], fun)

  def lifecycle_hooks, do: %{before_publish: [&__MODULE__.refuse/1]}

  def refuse(_payload), do: {:halt, "test publish refusal"}
end
