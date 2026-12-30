defmodule Barkpark.Content.Validation.ApiPublish do
  @moduledoc "Field errors that block an explicit API publish."

  alias Barkpark.Content.{FieldErrors, TypeShape, Validation}

  @doc """
  The errors by field, and the findings of the checks only a publish makes
  (`TypeShape`: text in a flat schema's number field, a bad web address). The
  field rules' findings are `Validation.check_findings/3`'s; like theirs, a
  nested address's message is the text under its field in the errors.
  """
  @spec check(map() | nil, String.t() | nil, map() | nil) :: {map(), [Validation.finding()]}
  def check(content, title, schema) do
    {errors, mode} = Validation.errors_with_schema_mode(content, title, schema)
    addresses = TypeShape.findings(content, schema)

    {errors, numbers} =
      if mode == :flat do
        {TypeShape.add_number_type_errors(errors, content, schema),
         TypeShape.number_type_findings(content, schema)}
      else
        {errors, []}
      end

    listed = Enum.map(addresses, &%{&1 | message: FieldErrors.text(&1)})

    {FieldErrors.add_findings(errors, addresses), numbers ++ listed}
  end
end
