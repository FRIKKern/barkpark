defmodule Barkpark.Search.RulesImport do
  @moduledoc """
  Bulk import of synonyms and decompound rules into one search surface (#23006).

  One file, CSV or JSON, holds both kinds. The import is all or nothing: every
  row is checked first, and one bad row writes none. A row that already exists
  for this surface, scope and workspace is counted as `unchanged`, so the same
  file can be imported again.

  ## CSV

  A header row names the columns `kind,from,to` (any order; `;` works as the
  separator too). `kind` is `one_way`, `alt_correction` (or `alt`) or
  `decompound`. For `decompound`, `from` is the compound and `to` its parts,
  split by `+` or spaces:

      kind,from,to
      one_way,roman,bok
      alt_correction,krim,krimroman
      decompound,barnebok,barne+bok

  ## JSON

      {"synonyms": [{"from": "roman", "to": "bok", "kind": "one_way"}],
       "decompounds": [{"compound": "barnebok", "parts": ["barne", "bok"]}]}

  A synonym's `to` may be a list of strings; each target becomes one row.

  ## Limits

  At most 2,000,000 bytes of text, 5,000 rules and 256 characters in any one
  field. A CSV file over the row limit stops parsing at the first row
  past it.
  """

  import Ecto.Query
  alias Barkpark.Repo
  alias Barkpark.Search.{Decompounds, Sanitizer, Synonym, Synonyms}

  @max_rows 5_000
  @max_bytes 2_000_000
  @max_field 256
  @synonym_kinds %{
    "one_way" => "one_way",
    "alt_correction" => "alt_correction",
    "alt" => "alt_correction"
  }

  @type summary :: %{
          synonyms: non_neg_integer(),
          decompounds: non_neg_integer(),
          created: non_neg_integer(),
          unchanged: non_neg_integer()
        }
  @type problem :: %{row: pos_integer() | nil, message: String.t()}

  @doc """
  Import `content` (the file's text) in `format` (`"csv"` or `"json"`).

  Returns the counts, or every problem found with its row number (the CSV
  line, or the 1-based position in the JSON list).
  """
  @spec run(String.t(), String.t(), String.t(), String.t(), binary() | nil) ::
          {:ok, summary()} | {:error, [problem()]}
  def run(surface, scope, format, content, workspace_id)
      when is_binary(surface) and is_binary(scope) do
    with {:ok, entries} <- parse(format, content),
         {:ok, rules} <- validate(entries) do
      write(surface, scope, rules, workspace_id)
    end
  end

  @doc "Parse `content` into `{row, kind, from, to}` entries, unchecked."
  def parse(format, content) when is_binary(content) do
    cond do
      byte_size(content) > @max_bytes ->
        {:error, [problem(nil, "the file is larger than #{@max_bytes} bytes")]}

      not String.valid?(content) ->
        {:error, [problem(nil, "file must be UTF-8 text")]}

      format == "csv" ->
        parse_csv(content)

      format == "json" ->
        parse_json(content)

      true ->
        {:error, [problem(nil, "format must be csv or json")]}
    end
  end

  def parse(_format, _content), do: {:error, [problem(nil, "content must be the file's text")]}

  # ── JSON ────────────────────────────────────────────────────────────────

  defp parse_json(content) do
    case Jason.decode(content) do
      {:ok, %{} = doc} when is_map_key(doc, "synonyms") or is_map_key(doc, "decompounds") ->
        with {:ok, syns} <- json_list(doc, "synonyms"),
             {:ok, decs} <- json_list(doc, "decompounds") do
          {:ok, json_synonyms(syns) ++ json_decompounds(decs)}
        end

      {:ok, _} ->
        {:error, [problem(nil, ~s(JSON must be an object with "synonyms" and/or "decompounds"))]}

      {:error, %Jason.DecodeError{position: pos}} ->
        {:error, [problem(nil, "not valid JSON (at byte #{pos})")]}
    end
  end

  defp json_list(doc, key) do
    case Map.get(doc, key, []) do
      list when is_list(list) -> {:ok, Enum.with_index(list, 1)}
      _ -> {:error, [problem(nil, "#{key} must be a list")]}
    end
  end

  defp json_synonyms(rows) do
    Enum.flat_map(rows, fn
      {%{"to" => []}, i} ->
        [{{"synonyms", i}, {:invalid, "to must not be an empty list"}, nil, nil}]

      {%{"to" => to} = row, i} when is_list(to) ->
        if Enum.all?(to, &is_binary/1),
          do: Enum.map(to, &{{"synonyms", i}, Map.get(row, "kind", "one_way"), row["from"], &1}),
          else: [{{"synonyms", i}, {:invalid, "every to must be a string"}, nil, nil}]

      {%{} = row, i} ->
        [{{"synonyms", i}, Map.get(row, "kind", "one_way"), row["from"], row["to"]}]

      {_other, i} ->
        [{{"synonyms", i}, {:invalid, "a rule must be an object"}, nil, nil}]
    end)
  end

  defp json_decompounds(rows) do
    Enum.map(rows, fn
      {%{} = row, i} -> {{"decompounds", i}, "decompound", row["compound"], row["parts"]}
      {_other, i} -> {{"decompounds", i}, {:invalid, "a rule must be an object"}, nil, nil}
    end)
  end

  # ── CSV ─────────────────────────────────────────────────────────────────

  defp parse_csv(content) do
    content = String.trim_leading(content, "\uFEFF")
    sep = if csv_separator(content) == ";", do: ?;, else: ?,

    case csv_rows(content, sep) do
      {:ok, [{header_line, header} | rows]} ->
        cols = Enum.map(header, &(&1 |> String.trim() |> String.downcase()))

        case Enum.map(~w(kind from to), &Enum.find_index(cols, fn c -> c == &1 end)) do
          [k, f, t] when is_integer(k) and is_integer(f) and is_integer(t) ->
            {:ok,
             for {line, cells} <- rows do
               {line, Enum.at(cells, k, ""), Enum.at(cells, f), Enum.at(cells, t)}
             end}

          _ ->
            {:error, [problem(header_line, "the header must name the columns kind, from and to")]}
        end

      {:ok, []} ->
        {:error, [problem(nil, "the file is empty")]}

      {:error, {:open_quote, line}} ->
        {:error, [problem(line, "a quoted field is not closed")]}

      {:error, {:too_many, line}} ->
        {:error, [problem(line, "at most #{@max_rows} rows per import")]}
    end
  end

  defp csv_separator(content) do
    header = content |> String.split(["\r\n", "\n"], parts: 2) |> hd()
    if String.contains?(header, ";") and not String.contains?(header, ","), do: ";", else: ","
  end

  # RFC 4180: quoted fields may hold the separator, newlines and doubled quotes.
  # The state `st` is `{rows, count, start, line, open}`: the records so far as
  # `{start line, cells}` (blank ones dropped), how many, the physical line the
  # current record starts on, the current line, and `open` — false outside
  # quotes, or the line the open quote is on. Parsing stops at the first record
  # past the header plus #{@max_rows} rules.
  defp csv_rows(text, sep), do: csv_rows(text, sep, {[], 0, 1, 1, false}, [], "")

  defp csv_rows(<<>>, _sep, {_, _, _, _, open}, _row, _field) when is_integer(open),
    do: {:error, {:open_quote, open}}

  defp csv_rows(<<>>, _sep, st, row, field) do
    with {:ok, {rows, _, _, _, _}} <- push_row(st, row, field), do: {:ok, Enum.reverse(rows)}
  end

  defp csv_rows(<<?", ?", rest::binary>>, sep, {_, _, _, _, open} = st, row, field)
       when is_integer(open),
       do: csv_rows(rest, sep, st, row, field <> "\"")

  defp csv_rows(<<?", rest::binary>>, sep, {_, _, _, _, open} = st, row, field)
       when is_integer(open),
       do: csv_rows(rest, sep, put_elem(st, 4, false), row, field)

  defp csv_rows(<<?\n, rest::binary>>, sep, {_, _, _, line, open} = st, row, field)
       when is_integer(open),
       do: csv_rows(rest, sep, put_elem(st, 3, line + 1), row, field <> "\n")

  defp csv_rows(<<c::utf8, rest::binary>>, sep, {_, _, _, _, open} = st, row, field)
       when is_integer(open),
       do: csv_rows(rest, sep, st, row, field <> <<c::utf8>>)

  defp csv_rows(<<?", rest::binary>>, sep, {_, _, _, line, false} = st, row, ""),
    do: csv_rows(rest, sep, put_elem(st, 4, line), row, "")

  defp csv_rows(<<c, rest::binary>>, sep, st, row, field) when c == sep,
    do: csv_rows(rest, sep, st, [field | row], "")

  defp csv_rows(<<?\r, ?\n, rest::binary>>, sep, st, row, field),
    do: next_record(rest, sep, st, row, field)

  defp csv_rows(<<?\n, rest::binary>>, sep, st, row, field),
    do: next_record(rest, sep, st, row, field)

  defp csv_rows(<<c::utf8, rest::binary>>, sep, st, row, field),
    do: csv_rows(rest, sep, st, row, field <> <<c::utf8>>)

  defp next_record(rest, sep, st, row, field) do
    case push_row(st, row, field) do
      {:ok, {rows, count, _start, line, open}} ->
        csv_rows(rest, sep, {rows, count, line + 1, line + 1, open}, [], "")

      error ->
        error
    end
  end

  defp push_row({rows, count, start, line, open}, row, field) do
    case Enum.reverse([field | row]) do
      blank when blank in [[], [""]] -> {:ok, {rows, count, start, line, open}}
      _ when count > @max_rows -> {:error, {:too_many, start}}
      cells -> {:ok, {[{start, cells} | rows], count + 1, start, line, open}}
    end
  end

  # ── checks ──────────────────────────────────────────────────────────────

  defp validate(entries) when length(entries) > @max_rows,
    do: {:error, [problem(nil, "at most #{@max_rows} rows per import")]}

  defp validate([]), do: {:error, [problem(nil, "the file holds no rules")]}

  defp validate(entries) do
    {rules, problems} =
      Enum.reduce(entries, {[], []}, fn {row, kind, from, to}, {ok, bad} ->
        case rule(kind, from, to) do
          {:ok, rule} -> {[rule | ok], bad}
          {:error, message} -> {ok, [problem(row, message) | bad]}
        end
      end)

    if problems == [],
      do: {:ok, rules |> Enum.reverse() |> Enum.uniq()},
      else: {:error, Enum.reverse(problems)}
  end

  defp rule({:invalid, message}, _from, _to), do: {:error, message}

  defp rule(kind, from, to) when is_binary(kind) do
    case Enum.find([{"kind", kind}, {"from", from}, {"to", to}], &too_long?(elem(&1, 1))) do
      nil -> known_rule(kind, from, to)
      {field, _} -> {:error, "#{field} is longer than #{@max_field} characters"}
    end
  end

  defp rule(_kind, _from, _to), do: {:error, "kind must be a string"}

  defp too_long?(value) when is_binary(value), do: String.length(value) > @max_field
  defp too_long?(values) when is_list(values), do: Enum.any?(values, &too_long?/1)
  defp too_long?(_), do: false

  defp known_rule(kind, from, to) do
    case kind |> String.trim() |> String.downcase() do
      "decompound" -> decompound_rule(from, to)
      "" -> {:error, "kind is required"}
      other -> synonym_rule(Map.get(@synonym_kinds, other), text(from), text(to))
    end
  end

  defp decompound_rule(compound, parts) do
    case Decompounds.normalize(compound, parts) do
      {:ok, compound, parts} ->
        joined = Enum.join(parts, " ")

        if String.length(joined) > @max_field,
          do: {:error, "to is longer than #{@max_field} characters"},
          else: {:ok, {"decompound", compound, joined}}

      error ->
        error
    end
  end

  defp synonym_rule(nil, _from, _to),
    do: {:error, "kind must be one_way, alt_correction or decompound"}

  defp synonym_rule(_kind, "", _to), do: {:error, "from is required"}
  defp synonym_rule(_kind, _from, ""), do: {:error, "to is required"}
  defp synonym_rule(_kind, same, same), do: {:error, "from and to are the same"}
  defp synonym_rule(kind, from, to), do: {:ok, {kind, from, to}}

  defp text(value) when is_binary(value), do: Sanitizer.normalize(value)
  defp text(_), do: ""

  defp problem(row, message), do: %{row: row_label(row), message: message}

  defp row_label({list, i}), do: "#{list}[#{i}]"
  defp row_label(row), do: row

  # ── write ───────────────────────────────────────────────────────────────

  defp write(surface, scope, rules, workspace_id) do
    existing = existing_keys(surface, scope, workspace_id)
    {known, fresh} = Enum.split_with(rules, &MapSet.member?(existing, &1))

    Repo.transaction(fn ->
      Enum.each(fresh, fn {kind, from, to} ->
        attrs = %{"kind" => kind, "from" => from, "to" => to, "source" => "manual"}

        case Synonyms.create(surface, scope, attrs, workspace_id) do
          {:ok, _} -> :ok
          {:error, cs} -> Repo.rollback([problem(nil, "#{from} → #{to}: #{error_text(cs)}")])
        end
      end)
    end)
    |> case do
      {:ok, :ok} ->
        {:ok,
         %{
           synonyms: Enum.count(rules, &(elem(&1, 0) != "decompound")),
           decompounds: Enum.count(rules, &(elem(&1, 0) == "decompound")),
           created: length(fresh),
           unchanged: length(known)
         }}

      {:error, problems} ->
        {:error, problems}
    end
  end

  # The rows this surface, scope and workspace already hold. Its own rows only:
  # a shared NULL-workspace rule does not stop a workspace keeping its own copy.
  defp existing_keys(surface, scope, workspace_id) do
    from(s in Synonym,
      where: s.surface == ^surface and s.scope == ^scope,
      select: {s.kind, s.from_query, s.to_query}
    )
    |> own_rows(workspace_id)
    |> Repo.all()
    |> MapSet.new()
  end

  defp own_rows(query, nil), do: where(query, [s], is_nil(s.workspace_id))
  defp own_rows(query, ws), do: where(query, [s], s.workspace_id == ^ws)

  defp error_text(%Ecto.Changeset{errors: [{_field, {message, _}} | _]}), do: message
  defp error_text(_), do: "could not be saved"
end
