defmodule Barkpark.Media.Transform.ParamShape do
  @moduledoc """
  Refuses a transform parameter whose value is not a single string.

  Plug parses `?w[x]=1` into `%{"w" => %{"x" => "1"}}` and `?w[]=1` into
  `%{"w" => ["1"]}`. The transform parsers read every value as a string, so
  such a value is refused up front as `{:error, {:invalid_param, name, _}}`,
  which the media controller answers with 400 `invalid_transform_param`.
  """

  @doc """
  `:ok` when every name in `names` that `params` carries has a string value,
  else `{:error, {:invalid_param, name, message}}` for the first that does not.
  """
  @spec check(map(), [String.t()]) :: :ok | {:error, {:invalid_param, String.t(), String.t()}}
  def check(params, names) when is_map(params) do
    case Enum.find(names, &not_single?(Map.get(params, &1))) do
      nil -> :ok
      name -> {:error, {:invalid_param, name, "must be a single value"}}
    end
  end

  defp not_single?(nil), do: false
  defp not_single?(value), do: not is_binary(value)
end
