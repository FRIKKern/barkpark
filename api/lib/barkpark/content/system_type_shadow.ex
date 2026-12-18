defmodule Barkpark.Content.SystemTypeShadow do
  @moduledoc """
  Keeps customer content types out of the names Barkpark's own document
  types use (#23079).

  `Content.Writer.system_types/0` lists the types the platform writes itself
  (`task`, `tag`, `ticket`, ...). They share one name space with customer
  types, so a customer `POST /v1/schemas/:dataset` of `task` replaced the
  platform's own `task` schema in place. Customer schema apply now refuses
  such a name with a 422 `validation_failed` that names the system type.

  Only the customer endpoint asks. The platform's own writers
  (`TagRegistry`, `Plugins.Bootstrap`, workspace provisioning) call
  `Content.upsert_schema/3` directly and are unaffected. A row a workspace
  already holds keeps serving reads and can still be deleted; the migration
  is docs/ops/system-type-shadowing.md.
  """

  alias Barkpark.Content.Writer

  @hint "Pick a name of your own, e.g. a prefixed one (acme_task). Moving an existing type: docs/ops/system-type-shadowing.md."

  @doc "`:ok`, or the refusal for a schema whose `name` is a system type."
  @spec check(map()) :: :ok | {:error, {:validation_failed, String.t(), map(), String.t()}}
  def check(attrs) when is_map(attrs) do
    name = Map.get(attrs, "name") || Map.get(attrs, :name)

    if is_binary(name) and name in Writer.system_types() do
      msg = "#{inspect(name)} is a Barkpark system type; a customer type cannot shadow it"
      {:error, {:validation_failed, "schema name", %{"name" => [msg]}, @hint}}
    else
      :ok
    end
  end
end
