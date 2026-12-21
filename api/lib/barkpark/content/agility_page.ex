defmodule Barkpark.Content.AgilityPage do
  @moduledoc """
  Checks Agility field definitions and block bindings on the merged page.
  The place layout identifies Seam 1. Other schemas can use the same top-level keys.
  """

  @modes %{
    "string" => "text",
    "text" => "text",
    "portableDoc" => "rich",
    "image" => "media",
    "url" => "link",
    "boolean" => nil,
    "number" => nil
  }

  def page?(%{"sections" => sections}) when is_list(sections) do
    Enum.any?(sections, &match?(%{"layout" => %{"mode" => "place"}, "blocks" => _}, &1))
  end

  def page?(_), do: false

  def check("page", base, content, opts) do
    if opts[:api_shape_checks] == true and (page?(content) or stored_page?(base)) do
      with {:ok, fields} <- fields(content),
           :ok <- values(content) do
        bindings(Map.get(content, "sections", []), fields)
      end
    else
      :ok
    end
  end

  def check(_, _, _, _), do: :ok

  # With no draft, Mutations supplies the published page through a lazy lookup.
  defp stored_page?(base) when is_function(base, 0), do: stored_page?(base.())
  defp stored_page?(%{content: content}), do: page?(content)
  defp stored_page?(content), do: page?(content)

  # An omitted field list allows bindings to external data. An empty list declares no fields.
  defp fields(%{"fields" => list}) when is_list(list) and length(list) <= 500 do
    list
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, %{}}, fn {field, index}, {:ok, acc} ->
      with %{"name" => name, "title" => title, "type" => type} <- field,
           true <- path?(name) and not Map.has_key?(acc, name),
           true <- is_binary(title) and String.trim(title) != "",
           true <- Map.has_key?(@modes, type) do
        {:cont, {:ok, Map.put(acc, name, type)}}
      else
        _ -> {:halt, invalid_field(index)}
      end
    end)
  end

  defp fields(%{"fields" => _}), do: invalid("fields", "Use an array of up to 500 fields.")
  defp fields(_), do: {:ok, nil}

  defp invalid_field(index),
    do:
      invalid(
        "fields[#{index}]",
        "Use a unique field path, a nonblank title and a supported field type."
      )

  defp values(%{"values" => values}) when not is_map(values),
    do: invalid("values", "Send field values as an object.")

  defp values(_), do: :ok

  defp bindings(sections, _) when not is_list(sections),
    do: invalid("sections", "Send the page sections as an array.")

  defp bindings(sections, fields) do
    Enum.find_value(Enum.with_index(sections), :ok, fn
      {%{"blocks" => blocks}, i} when is_list(blocks) ->
        Enum.find_value(Enum.with_index(blocks), fn
          {%{"binding" => binding}, j} ->
            unless valid_binding?(binding, fields) do
              invalid(
                "sections[#{i}].blocks[#{j}].binding",
                "Use a declared field and a compatible binding mode."
              )
            end

          _ ->
            nil
        end)

      _ ->
        nil
    end)
  end

  defp valid_binding?(%{"field" => name} = binding, fields) do
    path?(name) and (is_nil(fields) or Map.has_key?(fields, name)) and
      valid_mode?(binding, fields)
  end

  defp valid_binding?(_, _), do: false

  defp valid_mode?(%{"mode" => mode, "field" => name}, fields) do
    mode in ~w(rich text media link) and (is_nil(fields) or @modes[fields[name]] == mode)
  end

  defp valid_mode?(%{"field" => name}, fields) do
    is_nil(fields) or not is_nil(@modes[fields[name]])
  end

  # Same dotted paths as Agility's fieldPath.
  defp path?(name) when is_binary(name) do
    Enum.all?(String.split(name, "."), fn part ->
      part not in ~w(__proto__ constructor prototype) and
        Regex.match?(~r/\A[A-Za-z_][A-Za-z0-9_-]*\z/, part)
    end)
  end

  defp path?(_), do: false

  defp invalid(path, reason),
    do:
      {:error,
       {:validation_failed, "document", %{path => [reason]},
        "Correct the indicated page field or binding and retry."}}
end
