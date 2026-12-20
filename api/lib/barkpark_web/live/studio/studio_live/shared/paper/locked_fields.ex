defmodule BarkparkWeb.Studio.StudioLive.Shared.Paper.LockedFields do
  @moduledoc false
  # A Desk field lock (`Barkpark.Content.ReadOnlyFields`, owner ruling #35)
  # refuses a paper edit with `{:read_only_fields, paths}`. The editor names
  # each locked field by its schema label instead of a bare "Edit failed".

  use Gettext, backend: BarkparkWeb.Gettext
  import Phoenix.Component, only: [assign: 2]
  import Phoenix.LiveView, only: [put_flash: 3]

  alias Barkpark.Content
  alias BarkparkWeb.ScopeHelpers

  @doc false
  def refuse(socket, paths) do
    paper = socket.assigns[:paper_doc]
    type = if is_map(paper), do: Map.get(paper, :type)
    message = message(paths, type, socket.assigns.dataset, ScopeHelpers.scope_opts(socket))

    socket
    |> put_flash(:error, message)
    |> assign(save_status: "Save failed", last_paper_save_ok?: false)
  end

  @doc false
  # "This field is locked: Title." A path with no schema field keeps the name
  # the server gave it.
  def message(paths, type, dataset, opts) do
    fields = schema_fields(type, dataset, opts)
    labels = paths |> Enum.map(&label(&1, fields)) |> Enum.uniq()

    ngettext(
      "This field is locked: %{fields}.",
      "These fields are locked: %{fields}.",
      length(labels),
      fields: Enum.join(labels, ", ")
    )
  end

  defp schema_fields(type, dataset, opts) when is_binary(type) do
    case Content.resolve_schema(type, dataset, opts) do
      {:ok, %{fields: fields}} when is_list(fields) -> maps(fields)
      _ -> []
    end
  end

  defp schema_fields(_type, _dataset, _opts), do: []

  # "details.fixed" reads "Details › Fixed" when each step has a schema field.
  defp label(path, fields) when is_binary(path),
    do: path |> String.split(".") |> labels(fields, []) || path

  defp label(path, _fields), do: to_string(path)

  defp labels([], _fields, acc), do: acc |> Enum.reverse() |> Enum.join(" › ")

  defp labels([name | rest], fields, acc) do
    case Enum.find(fields, &(field_name(&1) == name)) do
      nil -> nil
      field -> labels(rest, child_fields(field), [field_label(field, name) | acc])
    end
  end

  # An object's own fields; for an array, its members' fields (a member adds
  # no step to the path).
  defp child_fields(%{"fields" => fields}) when is_list(fields), do: maps(fields)
  defp child_fields(%{"of" => %{} = member}), do: child_fields(member)

  defp child_fields(%{"of" => members}) when is_list(members),
    do: Enum.flat_map(members, &child_fields/1)

  defp child_fields(_field), do: []

  defp maps(list), do: Enum.filter(list, &is_map/1)

  defp field_name(field), do: Map.get(field, "name") || Map.get(field, :name)

  defp field_label(field, name) do
    case Map.get(field, "title") || Map.get(field, :title) do
      title when is_binary(title) and title != "" -> title
      _ -> name
    end
  end
end
