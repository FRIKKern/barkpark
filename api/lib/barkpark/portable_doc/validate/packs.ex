defmodule Barkpark.PortableDoc.Validate.Packs do
  @moduledoc """
  Compile the checked-in schemas once. A declaration can select only these
  packs. It never names a file to open or changes a process-wide registry.
  """

  alias Barkpark.PortableDoc.Spec
  alias Barkpark.PortableDoc.Spec.Packs
  alias Barkpark.PortableDoc.Validate.Schema

  @external_resource Spec.path()
  @core Spec.path()
        |> File.read!()
        |> Jason.decode!(objects: :ordered_objects)
        |> Schema.compile()

  for name <- Packs.names() do
    @external_resource Packs.path(name)
  end

  raw =
    Map.new(Packs.names(), fn name ->
      {name, Packs.path(name) |> File.read!() |> Jason.decode!()}
    end)

  # With both packs selected, the tasks fields replace data-viz's query
  # exclusion. Keep both variants compiled in schema property order.
  with_queries =
    Enum.reduce(raw["tasks"]["x-extensions"], raw["data-viz"], fn {type, fields}, schema ->
      update_in(schema, ["definitions", "blocks", type], fn block ->
        block |> Map.delete("not") |> update_in(["properties"], &Map.merge(&1, fields))
      end)
    end)

  @packs Map.new(Map.put(raw, :with_queries, with_queries), fn {name, schema} ->
           {name,
            schema |> Spec.json() |> Jason.decode!(objects: :ordered_objects) |> Schema.compile()}
         end)

  def core, do: @core

  def for_doc(%{"packs" => names}) when is_list(names) do
    names = MapSet.new(names)

    Enum.reduce(Packs.names(), @core, fn name, schema ->
      if name in names do
        key = if name == "data-viz" and "tasks" in names, do: :with_queries, else: name
        Schema.extend(schema, Map.fetch!(@packs, key))
      else
        schema
      end
    end)
  end

  def for_doc(_), do: @core
end
