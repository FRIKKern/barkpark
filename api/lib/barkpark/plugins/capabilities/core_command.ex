defmodule Barkpark.Plugins.Capabilities.CoreCommand do
  @moduledoc false

  # Build a fully-formed core command map (string keys, all required fields).
  def core_cmd(id, noun, verb, summary, method, path, auth_tier, opts) do
    base = %{
      "id" => id,
      "noun" => noun,
      "verb" => verb,
      "summary" => summary,
      "http" => %{"method" => method, "path_template" => path},
      "auth_tier" => auth_tier,
      "args" => Keyword.get(opts, :args, []),
      "flags" => Keyword.get(opts, :flags, []),
      # REQUIRED, never defaulted (PDS-D302): a `writes` that fails open is how
      # 16 mutators shipped advertised as read-only. `core_commands/0` is a
      # runtime function, so this raises on the first /v1/capabilities request,
      # not at boot — the manifest contract test is the real guard, and every
      # call site must state the bit out loud.
      "writes" => Keyword.fetch!(opts, :writes),
      "batch" => Keyword.get(opts, :batch, false),
      "paginated" => Keyword.get(opts, :paginated, false),
      "dry_run" => Keyword.get(opts, :dry_run, false),
      "default_output" => Keyword.get(opts, :default_output, "table"),
      "source" => "core"
    }

    base =
      case Keyword.fetch(opts, :mutation_op) do
        {:ok, op} -> Map.put(base, "mutation_op", op)
        :error -> base
      end

    base =
      case Keyword.fetch(opts, :set_key) do
        {:ok, key} -> Map.put(base, "set_key", key)
        :error -> base
      end

    base =
      case Keyword.fetch(opts, :views) do
        {:ok, views} -> Map.put(base, "views", views)
        :error -> base
      end

    base =
      case Keyword.fetch(opts, :timeout_seconds) do
        {:ok, seconds} when is_integer(seconds) and seconds > 0 ->
          Map.put(base, "timeout_seconds", seconds)

        :error ->
          base
      end

    case Keyword.fetch(opts, :scoped_prefix) do
      {:ok, prefix} -> Map.put(base, "scoped_prefix", prefix)
      :error -> base
    end
  end

  def arg(name, required, type, summary) do
    %{"name" => name, "required" => required, "type" => type, "summary" => summary}
  end

  def flag(name, type, summary, opts \\ []) do
    base = %{"name" => name, "type" => type, "summary" => summary}

    base
    |> maybe_put("default", Keyword.fetch(opts, :default))
    |> maybe_put("repeatable", Keyword.fetch(opts, :repeatable))
  end

  defp maybe_put(map, key, {:ok, value}), do: Map.put(map, key, value)
  defp maybe_put(map, _key, :error), do: map
end
