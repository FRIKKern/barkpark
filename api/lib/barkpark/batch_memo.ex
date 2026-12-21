defmodule Barkpark.BatchMemo do
  @moduledoc """
  Shares lookups only while one batch phase runs in the calling process.
  Each transaction attempt and each post-commit queue starts fresh, including
  nested calls. A failed lookup leaves the next item free to retry.
  """

  def run(phase, fun) do
    key = {__MODULE__, phase}
    previous = Process.put(key, %{})

    try do
      fun.()
    after
      if previous, do: Process.put(key, previous), else: Process.delete(key)
    end
  end

  def fetch(phase, input, lookup) do
    key = {__MODULE__, phase}

    case Process.get(key) do
      %{^input => result} ->
        result

      %{} = memo ->
        result = lookup.()
        Process.put(key, Map.put(memo, input, result))
        result

      nil ->
        lookup.()
    end
  end
end
