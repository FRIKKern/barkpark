defmodule BarkparkWeb.Studio.StudioLive.Shared.Paper.LockedFields do
  @moduledoc false
  # A Desk field lock (`Barkpark.Content.ReadOnlyFields`, owner ruling #35)
  # refuses a paper edit with `{:read_only_fields, paths}`. The editor names
  # each locked field by its schema label instead of a bare "Edit failed".
  #
  # The lock is checked before the reader's view of the paper, so a path can
  # name a field this editor may not read. A path is named only when every
  # step is an exact, declared field name, and every field the path can mean
  # (array members, rich-text block and inline types) is readable by this
  # caller on its own, is not hidden in Studio, and has the same label. Any
  # other path is left out; with none left, the message names no field.
  #
  # The caller is graded without admin (`ViewerClamp.context/1`): Desk locks
  # apply only to a seat that is not a workspace admin (`Shared.hook_opts/1`),
  # but `CallerContext.from_conn/1` grades a service token by its global
  # `admin` permission alone.

  use Gettext, backend: BarkparkWeb.Gettext
  import Phoenix.Component, only: [assign: 2]
  import Phoenix.LiveView, only: [put_flash: 3]

  alias Barkpark.Content
  alias Barkpark.Content.Envelope
  alias Barkpark.PortableDoc.FieldVocabulary
  alias BarkparkWeb.ScopeHelpers
  alias BarkparkWeb.Studio.StudioLive.ViewerClamp

  @doc false
  def refuse(socket, paths) do
    socket
    |> put_flash(:error, message(socket, paths))
    |> assign(save_status: "Save failed", last_paper_save_ok?: false)
  end

  @doc false
  def message(socket, paths) do
    paper = socket.assigns[:paper_doc]
    type = if is_map(paper), do: Map.get(paper, :type)
    schema = schema(type, socket.assigns.dataset, ScopeHelpers.scope_opts(socket))
    text(paths, schema, ViewerClamp.context(socket))
  end

  @doc false
  # "This field is locked: Title." for the paths `caller` may see.
  def text(paths, schema, caller) do
    case shown(paths, schema, caller) do
      [] ->
        gettext("This edit changes a locked field.")

      labels ->
        ngettext(
          "This field is locked: %{fields}.",
          "These fields are locked: %{fields}.",
          length(labels),
          fields: Enum.join(labels, ", ")
        )
    end
  end

  # Two fields with the same label are told apart by their path.
  defp shown(paths, schema, caller) do
    named =
      for path <- Enum.uniq(List.wrap(paths)),
          is_binary(path),
          label = label(path, schema, caller),
          is_binary(label),
          do: {path, label}

    counts = Enum.frequencies_by(named, &elem(&1, 1))

    Enum.map(named, fn {path, label} ->
      if counts[label] > 1, do: "#{label} (#{path})", else: label
    end)
  end

  defp schema(type, dataset, opts) when is_binary(type) do
    case Content.resolve_schema(type, dataset, opts) do
      {:ok, schema} -> schema
      _ -> nil
    end
  end

  defp schema(_type, _dataset, _opts), do: nil

  defp label(path, schema, caller) do
    chains = path |> String.split(".") |> chains(maps(schema_fields(schema)))

    with true <- chains != [],
         true <- Envelope.content_field_readable?(schema, path, caller),
         true <- Enum.all?(List.flatten(chains), &shown?(&1, caller)),
         [label] <- chains |> Enum.map(&chain_label/1) |> Enum.uniq() do
      label
    else
      _ -> nil
    end
  end

  # Each field on every chain (ancestors and every matching member included),
  # checked as a declaration of its own. The path walk above reads a numeric
  # step as an array index and trims keys, so it cannot vouch for a field
  # named "2026" or " note".
  defp shown?(field, caller) do
    not hidden?(field) and
      Envelope.content_field_readable?(%{"fields" => [field]}, field_name(field), caller, nil)
  end

  # Every run of schema fields the path can name, one field per step.
  defp chains([], _fields), do: [[]]

  defp chains([name | rest], fields) do
    for field <- fields, field_name(field) == name, chain <- chains(rest, children(field)) do
      [field | chain]
    end
  end

  # An object's fields; an array's member fields (a member adds no step);
  # a rich-text field's block and inline object fields.
  defp children(%{"type" => "richText"} = field) do
    %{objects: objects, inline_objects: inline} = FieldVocabulary.from_field(field)
    (Map.values(objects) ++ Map.values(inline)) |> Enum.flat_map(&List.wrap/1) |> maps()
  end

  defp children(%{"fields" => fields}) when is_list(fields), do: maps(fields)
  defp children(%{"of" => %{} = member}), do: children(member)

  defp children(%{"of" => members}) when is_list(members),
    do: members |> maps() |> Enum.flat_map(&children/1)

  defp children(_field), do: []

  defp chain_label(chain), do: Enum.map_join(chain, " › ", &field_label/1)

  defp field_label(field) do
    case Map.get(field, "title") || Map.get(field, :title) do
      title when is_binary(title) and title != "" -> title
      _ -> field_name(field)
    end
  end

  defp hidden?(field), do: Map.get(field, "hidden", Map.get(field, :hidden)) not in [nil, false]

  defp field_name(field), do: Map.get(field, "name") || Map.get(field, :name)

  defp schema_fields(%{fields: fields}) when is_list(fields), do: fields
  defp schema_fields(%{"fields" => fields}) when is_list(fields), do: fields
  defp schema_fields(_schema), do: []

  defp maps(list), do: Enum.filter(list, &is_map/1)
end
