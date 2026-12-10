defmodule Barkpark.Content.Validation.ApiPublish do
  @moduledoc "Field errors that block an explicit API publish."

  alias Barkpark.Content.{FieldErrors, TypeShape, Validation}

  @spec errors(map() | nil, String.t() | nil, map() | nil) :: map()
  def errors(content, title, schema) do
    {errors, mode} = Validation.errors_with_schema_mode(content, title, schema)

    errors =
      if mode == :flat,
        do: TypeShape.add_number_type_errors(errors, content, schema),
        else: errors

    FieldErrors.add_findings(errors, TypeShape.findings(content, schema))
  end
end
