defmodule Barkpark.Plugins.Sheets.FnSpec do
  @moduledoc "Builders for `Engine.function_specs/0` entries, shared with `TextSplit`."

  def fspec(name, args, doc), do: %{name: name, args: args, doc: doc}
  def farg(name), do: %{name: name, optional: false, variadic: false}
  def fopt(name), do: %{name: name, optional: true, variadic: false}
  def frest(name), do: %{name: name, optional: true, variadic: true}
end
