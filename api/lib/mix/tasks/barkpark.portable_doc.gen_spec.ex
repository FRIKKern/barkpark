defmodule Mix.Tasks.Barkpark.PortableDoc.GenSpec do
  @moduledoc """
  Write core and the independently versioned PortableDoc packs.
  With `--out FILE`, export just the public core schema.

      mix barkpark.portable_doc.gen_spec
      mix barkpark.portable_doc.gen_spec --out /tmp/core.schema.json
  """
  use Mix.Task

  alias Barkpark.PortableDoc.Spec

  @shortdoc "Write PortableDoc core and pack schemas"
  @requirements ["compile"]

  @impl Mix.Task
  def run(args) do
    {opts, _rest, _invalid} = OptionParser.parse(args, strict: [out: :string])
    files = if opts[:out], do: %{opts[:out] => Spec.json()}, else: Spec.files()

    for {path, json} <- files do
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, json)
      Mix.shell().info("wrote #{path} (#{byte_size(json)} bytes)")
    end
  end
end
