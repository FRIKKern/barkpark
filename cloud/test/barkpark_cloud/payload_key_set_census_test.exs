defmodule BarkparkCloud.PayloadKeySetCensus.Extract do
  @moduledoc """
  The Side-A extractor: the LITERAL map keys a serializer emits, read off the
  Elixir AST (`Code.string_to_quoted!/1`), never off a regex.

  Why not a regex: a regex over `barkpark_json/6`'s base map literal sees 35
  keys. The function's actual payload is 56 — the other 21 are added by the
  `merge_*` pipeline it pipes the base through. A regex is 38% blind to the very
  thing this census exists to check, and blind SILENTLY.

  ## What it walks, and what it refuses to walk

  Bounded on purpose, in both directions:

    * a clause's RESULT expression only — either a map literal, or a pipe. The
      other statements are ignored, because `census/3` builds a `select: %{…}`
      Ecto fragment on the way to its result and folding that in would put
      four query-shape keys into a WIRE census.
    * a pipe's steps go ONE level deep. A transitive walk that follows every
      local call over-collects a helper's private shapes (`console`, `payload`,
      `status`, `steps`, `error` all leak in from `scrub_entry/2` and friends)
      and the allowlist becomes a junk drawer that hides a real divergence.

  A piped local call contributes either as a PRODUCER (its own clause result is
  a map literal — `deployment_json/1`) or as a MERGER (it `Map.put`/`Map.merge`s
  onto its first parameter — `merge_pressure/2`). Nothing else.

  ## The two measured blind spots this exists to NOT have

  1. GUARDED CLAUSES. An AST match on `{:def | :defp, _, [{name, _, args} | _]}`
     silently drops every clause whose head is `{:when, _, [head, guard]}`.
     Measured on this tree: 42 keys instead of 56 for the `barkpark_json`
     family — a 14-key loss with no error and no warning, and the 14 are every
     pressure vital, i.e. exactly the keys the census exists to check.
     `head_sig/2` unwraps `:when`; `unwrap_when: false` reproduces the blind
     version so the test can quote both counts.

  2. VARIABLE KEYS. `merge_job_status/4` writes
     `Map.merge(map, %{status_key => …, error_key => …})` where both keys are
     PARAMETERS. A literal extractor cannot see them, and four real payload keys
     (`provision_status`, `provision_error`, and their deprovision twins) would
     surface as FALSE "decoded but never emitted". So the pipe binds the call
     site's literal arguments to the callee's parameter names, and a key that is
     STILL not literal after that binding is reported as an unresolvable refusal
     citing `<file>:<line>` — never dropped.
  """

  @type payload :: %{top: MapSet.t(), nested: %{binary => MapSet.t()}, unresolvable: [binary]}

  @doc "The payload a serializer emits: top-level keys, nested literal maps, refusals."
  @spec payload(binary, {atom, non_neg_integer}, keyword) :: payload
  def payload(path, {name, arity}, opts \\ []) do
    ast = ast(path, opts)

    case clauses(ast, name, arity, opts) do
      [] ->
        %{empty() | unresolvable: ["#{path}: no clause matched #{name}/#{arity}"]}

      cs ->
        cs |> Enum.map(&clause_payload(&1, ast, path, opts)) |> merge_payloads()
    end
  end

  @doc """
  The keys a ROUTE BODY adds on top of whatever its serializer returned.

  THE BLIND SPOT THIS CLOSES (dr-w18-bl-route-added-keys-escape-the-census).
  `payload/3` walks NAMED serializer entry functions. A key `Map.put` onto the
  payload inside a `get "/…" do … end` macro body is written by no named
  function at all, so it is structurally invisible to a census whose entire
  purpose is "cloud emits a key `json.Unmarshal` drops in silence". Measured on
  the tree this landed on: adding `Map.put(:dr_w18_fake_route_key, 1)` beside
  `Map.put(:scope, …)` on `GET /v1/deploy-ledger/census` left the whole file at
  "43 tests, 0 failures".

  SAME BOUNDS AS `payload/3`, deliberately. Only the `json(conn, 200, …)` arms
  are read — a 4xx arm's `%{error: …, detail: …}` is a REFUSAL envelope, not the
  payload a decoder struct is paired with, and folding it in would report
  `error`/`detail` as UNREAD keys of `DeployCensus`. The payload expression is
  then handed to the same `resolve_result/5` a clause result goes through, so a
  route contributes exactly the writes a pipe step contributes and nothing else:
  the seed is a bare variable (`census = DeployLedger.census(…)`), which
  resolves to the empty payload, and only the route's OWN `Map.put`s survive.

  A route this cannot find, or one whose 200 arm carries no payload expression,
  is an UNRESOLVABLE refusal naming the verb and path — never an empty key set.
  That is what makes a rotted route path red instead of quietly censusing
  nothing: route paths and macro shapes move, and a walker that silently stops
  matching reports "no divergence" and passes.
  """
  @spec route_payload(binary, atom, binary, keyword) :: payload
  def route_payload(path, verb, route, opts \\ []) do
    ast = ast(path, opts)

    case route_bodies(ast, verb, route) do
      [] ->
        %{empty() | unresolvable: ["#{path}: no #{verb} #{route} route body"]}

      bodies ->
        case Enum.flat_map(bodies, &ok_payload_exprs/1) do
          [] ->
            %{
              empty()
              | unresolvable: ["#{path}: #{verb} #{route} has no json(conn, 200, …) payload"]
            }

          exprs ->
            exprs
            |> Enum.map(&resolve_result(&1, %{}, ast, path, opts))
            |> merge_payloads()
        end
    end
  end

  defp route_bodies(ast, verb, route) do
    {_, acc} =
      Macro.prewalk(ast, [], fn
        {^verb, _, [r, kw]} = node, acc when is_binary(r) and is_list(kw) ->
          if r == route and Keyword.has_key?(kw, :do),
            do: {node, [Keyword.get(kw, :do) | acc]},
            else: {node, acc}

        node, acc ->
          {node, acc}
      end)

    Enum.reverse(acc)
  end

  defp ok_payload_exprs(body) do
    {_, acc} =
      Macro.prewalk(body, [], fn
        {:json, _, [_conn, 200, payload]} = node, acc -> {node, [payload | acc]}
        node, acc -> {node, acc}
      end)

    Enum.reverse(acc)
  end

  @doc """
  The accumulator writes of a MERGER helper, extracted with an explicit binding
  environment. Used by the test to prove the unresolvable-key refusal against
  `merge_job_status/4` itself rather than a synthetic fixture: call it with `%{}`
  and the two variable keys must be REFUSED by name and line.
  """
  @spec merger_writes(binary, {atom, non_neg_integer}, map, keyword) :: payload
  def merger_writes(path, {name, arity}, bindings, opts \\ []) do
    ast = ast(path, opts)

    case clauses(ast, name, arity, opts) do
      [] ->
        %{empty() | unresolvable: ["#{path}: no clause matched #{name}/#{arity}"]}

      cs ->
        cs
        |> Enum.map(fn {params, body} ->
          collect_acc_writes(body, path, bindings, acc_var(params))
        end)
        |> merge_payloads()
    end
  end

  @doc "The literal map keys of a module attribute defined as `@name %{…}`."
  @spec attribute_map_keys(binary, atom) :: MapSet.t()
  def attribute_map_keys(path, attr) do
    {_, acc} =
      Macro.prewalk(ast(path, []), [], fn
        {:@, _, [{^attr, _, [{:%{}, _, _} = m]}]} = node, acc -> {node, [m | acc]}
        node, acc -> {node, acc}
      end)

    case acc do
      [m] -> map_literal(m, path, %{}).top
      _ -> MapSet.new()
    end
  end

  # `walker: :broken` neuters the walker on purpose. It is the mutation the
  # anti-vacuity floor exists to catch, kept IN the extractor so the floor can be
  # proven able to lose by the suite itself rather than by a manual edit nobody
  # reruns.
  defp ast(path, opts) do
    if Keyword.get(opts, :walker, :ok) == :broken do
      Code.string_to_quoted!("nil")
    else
      path |> File.read!() |> Code.string_to_quoted!()
    end
  end

  defp clauses(ast, name, arity, opts) do
    unwrap? = Keyword.get(opts, :unwrap_when, true)

    {_, acc} =
      Macro.prewalk(ast, [], fn
        {kw, _, [head, body]} = node, acc when kw in [:def, :defp] and is_list(body) ->
          case head_sig(head, unwrap?) do
            {^name, args} ->
              if length(args) == arity, do: {node, [{args, body} | acc]}, else: {node, acc}

            _ ->
              {node, acc}
          end

        node, acc ->
          {node, acc}
      end)

    Enum.reverse(acc)
  end

  # THE :when UNWRAP. Blind spot (1) in the moduledoc lives and dies here.
  defp head_sig({:when, _, [inner | _]}, true), do: head_sig(inner, true)
  defp head_sig({:when, _, _}, false), do: :no_match
  defp head_sig({name, _, args}, _) when is_atom(name) and is_list(args), do: {name, args}
  defp head_sig({name, _, nil}, _) when is_atom(name), do: {name, []}
  defp head_sig(_, _), do: :no_match

  defp clause_payload({_args, body}, ast, path, opts) do
    stmts = statements(body)
    resolve_result(List.last(stmts), assignments(stmts), ast, path, opts)
  end

  defp resolve_result({:%{}, _, _} = m, _assigns, _ast, path, _opts),
    do: map_literal(m, path, %{})

  defp resolve_result({:|>, _, _} = pipe, assigns, ast, path, opts) do
    [seed | steps] = flatten_pipe(pipe)

    seed_payload =
      case seed do
        {:%{}, _, _} = m ->
          map_literal(m, path, %{})

        {v, _, c} when is_atom(v) and is_atom(c) ->
          # A pipe seeded from a local binding (`base = %{…}` then `base |> …`).
          # A seed that is a bare PARAMETER contributes nothing on its own — the
          # first step is a producer in that shape (`d |> deployment_json()`).
          case Map.fetch(assigns, v) do
            {:ok, {:%{}, _, _} = m} -> map_literal(m, path, %{})
            _ -> empty()
          end

        _ ->
          empty()
      end

    merge_payloads([seed_payload | Enum.map(steps, &pipe_step(&1, ast, path, opts))])
  end

  defp resolve_result(other, _assigns, _ast, path, _opts) do
    %{
      empty()
      | unresolvable: [
          "#{path}:#{line_of(other)} clause result is neither a map literal nor a pipe"
        ]
    }
  end

  # `|> Map.put(:k, v)` / `|> Map.merge(%{…})` — the accumulator is the implicit
  # first argument, so the step carries only the write.
  defp pipe_step(
         {{:., _, [{:__aliases__, _, [:Map]}, :put]}, meta, [key, value]},
         _ast,
         path,
         _o
       ),
       do: put_payload(key, value, meta, path, %{})

  defp pipe_step(
         {{:., _, [{:__aliases__, _, [:Map]}, :merge]}, _m, [{:%{}, _, _} = lit]},
         _a,
         p,
         _o
       ),
       do: map_literal(lit, p, %{})

  defp pipe_step({fname, meta, call_args}, ast, path, opts)
       when is_atom(fname) and is_list(call_args) do
    arity = length(call_args) + 1

    case clauses(ast, fname, arity, opts) do
      [] ->
        %{
          empty()
          | unresolvable: ["#{path}:#{meta[:line]} piped call #{fname}/#{arity} has no clause"]
        }

      cs ->
        cs
        |> Enum.map(fn {params, body} ->
          # THE BINDING that makes blind spot (2) resolvable: the call site's
          # literal atoms are bound to the callee's parameter names, so
          # `%{status_key => …}` resolves to `:provision_status`.
          bindings = literal_bindings(params, call_args)

          case List.last(statements(body)) do
            {:%{}, _, _} = m -> map_literal(m, path, bindings)
            _ -> collect_acc_writes(body, path, bindings, acc_var(params))
          end
        end)
        |> merge_payloads()
    end
  end

  defp pipe_step(other, _ast, path, _opts),
    do: %{empty() | unresolvable: ["#{path}:#{line_of(other)} pipe step is not a call"]}

  defp collect_acc_writes(body, path, bindings, acc) do
    {_, payloads} =
      Macro.prewalk(body, [], fn
        {{:., _, [{:__aliases__, _, [:Map]}, :put]}, meta, [a, key, value]} = node, list ->
          if var_name(a) == acc,
            do: {node, [put_payload(key, value, meta, path, bindings) | list]},
            else: {node, list}

        {{:., _, [{:__aliases__, _, [:Map]}, :merge]}, _meta, [a, {:%{}, _, _} = m]} = node,
        list ->
          if var_name(a) == acc,
            do: {node, [map_literal(m, path, bindings) | list]},
            else: {node, list}

        node, list ->
          {node, list}
      end)

    merge_payloads(payloads)
  end

  defp put_payload(key, value, meta, path, bindings) do
    case literal_key(key, bindings) do
      {:ok, k} ->
        nested =
          case value do
            {:%{}, _, _} = m -> %{k => map_literal(m, path, bindings).top}
            _ -> %{}
          end

        %{top: MapSet.new([k]), nested: nested, unresolvable: []}

      :error ->
        %{
          empty()
          | unresolvable: [
              "#{path}:#{meta[:line]} unresolvable key in Map.put/3: #{Macro.to_string(key)}"
            ]
        }
    end
  end

  defp map_literal({:%{}, _meta, pairs}, path, bindings) do
    Enum.reduce(pairs, empty(), fn
      {k, v}, acc ->
        case literal_key(k, bindings) do
          {:ok, key} ->
            nested =
              case v do
                # A nested map literal is its OWN payload (`pressure`, `window`),
                # censused against its own Go struct. It is deliberately not
                # flattened into the parent: `pressure` the KEY and the pressure
                # BLOCK are two different contracts.
                {:%{}, _, _} = m -> Map.put(acc.nested, key, map_literal(m, path, bindings).top)
                _ -> acc.nested
              end

            %{acc | top: MapSet.put(acc.top, key), nested: nested}

          :error ->
            %{
              acc
              | unresolvable: [
                  "#{path}:#{line_of(k)} unresolvable key in map literal: #{Macro.to_string(k)}"
                  | acc.unresolvable
                ]
            }
        end

      other, acc ->
        %{
          acc
          | unresolvable: ["#{path}:#{line_of(other)} unresolvable map entry" | acc.unresolvable]
        }
    end)
  end

  defp literal_key(k, _bindings) when is_atom(k), do: {:ok, Atom.to_string(k)}
  defp literal_key(k, _bindings) when is_binary(k), do: {:ok, k}

  defp literal_key({v, _, c}, bindings) when is_atom(v) and is_atom(c) do
    case Map.fetch(bindings, v) do
      {:ok, a} when is_atom(a) -> {:ok, Atom.to_string(a)}
      {:ok, b} when is_binary(b) -> {:ok, b}
      _ -> :error
    end
  end

  defp literal_key(_, _), do: :error

  defp statements([{:do, {:__block__, _, stmts}}]), do: stmts
  defp statements([{:do, expr}]), do: [expr]
  defp statements(kw) when is_list(kw), do: [Keyword.get(kw, :do)]

  defp assignments(stmts) do
    Enum.reduce(stmts, %{}, fn
      {:=, _, [{v, _, c}, rhs]}, acc when is_atom(v) and is_atom(c) -> Map.put(acc, v, rhs)
      _, acc -> acc
    end)
  end

  defp flatten_pipe({:|>, _, [l, r]}), do: flatten_pipe(l) ++ [r]
  defp flatten_pipe(other), do: [other]

  defp literal_bindings(params, call_args) do
    params
    |> Enum.drop(1)
    |> Enum.zip(call_args)
    |> Enum.reduce(%{}, fn {p, a}, acc ->
      case {var_name(p), a} do
        {nil, _} -> acc
        {name, lit} when is_atom(lit) or is_binary(lit) -> Map.put(acc, name, lit)
        _ -> acc
      end
    end)
  end

  defp acc_var(params), do: params |> List.first() |> var_name()

  defp var_name({v, _, c}) when is_atom(v) and is_atom(c), do: v
  defp var_name(_), do: nil

  defp line_of({_, meta, _}) when is_list(meta), do: meta[:line] || 0
  defp line_of(_), do: 0

  defp empty, do: %{top: MapSet.new(), nested: %{}, unresolvable: []}

  defp merge_payloads(list) do
    Enum.reduce(list, empty(), fn p, acc ->
      %{
        top: MapSet.union(acc.top, p.top),
        nested: Map.merge(acc.nested, p.nested, fn _k, a, b -> MapSet.union(a, b) end),
        unresolvable: acc.unresolvable ++ p.unresolvable
      }
    end)
  end
end

defmodule BarkparkCloud.PayloadKeySetCensus.Go do
  @moduledoc """
  The Side-B extractor: the `json:"…"` struct tags of `internal/cloudclient/`,
  which is what actually DECODES the control plane's payloads for `bp`.

  `json.Unmarshal` drops an unmodelled key silently, so a decoder that never
  names a key cannot report it — the whole reason the UNREAD arm below is not
  observable from either side alone.
  """

  @doc "Every non-test Go source in the package, concatenated."
  @spec source(binary) :: binary
  def source(dir), do: dir |> paths() |> Enum.map_join("\n", &File.read!/1)

  @doc """
  The basenames of the non-test Go sources `source/1` concatenates.

  Same `paths/1` as `source/1` on purpose: the SITE arm pins this list, so the
  thing pinned and the thing scanned cannot drift apart.
  """
  @spec sources(binary) :: [binary]
  def sources(dir), do: dir |> paths() |> Enum.map(&Path.basename/1)

  defp paths(dir) do
    dir
    |> Path.join("*.go")
    |> Path.wildcard()
    |> Enum.reject(&String.ends_with?(&1, "_test.go"))
    |> Enum.sort()
  end

  @doc """
  The Go FIELD names of one struct that carry a real json tag, or nil when the
  struct does not exist.

  Field names, not tag names, because the RENDER arm below scans the reader for
  `d.PreviousSHA` — Go source refers to the field, never to the wire key.
  `json:"-"` fields (DeployCensus.Raw, DeliveriesPage.Raw) are excluded for the
  same reason `tags/1` excludes them: they are an explicit do-not-decode.
  """
  @spec struct_fields(binary, binary) :: MapSet.t() | nil
  def struct_fields(src, name) do
    case struct_body(src, name) do
      nil ->
        nil

      body ->
        ~r/^\s*([A-Z][A-Za-z0-9_]*)\s+[^\s]+\s+`json:"([^",]*)/m
        |> Regex.scan(body, capture: :all_but_first)
        |> Enum.reject(fn [_f, tag] -> tag in ["", "-"] end)
        |> Enum.map(fn [f, _tag] -> f end)
        |> MapSet.new()
    end
  end

  @doc "The json tag names of one struct, or nil when the struct does not exist."
  @spec struct_tags(binary, binary) :: MapSet.t() | nil
  def struct_tags(src, name) do
    case struct_body(src, name) do
      nil -> nil
      body -> tags(body)
    end
  end

  # The BODY of one struct — the text between its own braces and NOTHING past
  # them — or nil when the struct does not exist.
  #
  # MEASURED FALLTHROUGH (dr-w34-followup-struct-tags-fallthrough). The previous
  # regex was `^type NAME struct \{\n(.*?)\n\}$/ms`. A FIELDLESS struct writes
  # its closing brace on the line straight after the opening one, so the `\n`
  # that `(.*?)` needs before `\}` had already been consumed by `\{\n` — the
  # lazy body therefore ran on to the closing brace of the NEXT struct in the
  # file and swallowed its fields whole. Emptying `type DeployCoverageSite
  # struct` made the PHANTOM arm report nine tags of `DeployCoverageCohorts` as
  # phantoms OF DeployCoverageSite: red for the right reason by accident, and
  # naming the wrong struct. The same fallthrough attributes a NEIGHBOUR's tags
  # to a struct that has some of its own, which is a red nobody can act on.
  #
  # The replacement refuses to cross a column-0 `}`: a body is the run of lines
  # that are NOT a bare closing brace. Nested anonymous structs are unaffected —
  # gofmt indents their braces, so only the struct's own terminator sits at
  # column 0. The second clause is the one-line form gofmt writes for a struct
  # with no fields at all (`type X struct{}`), whose body is empty by definition.
  @spec struct_body(binary, binary) :: binary | nil
  defp struct_body(src, name) do
    multiline = ~r/^type #{name} struct \{\n((?:(?!^\}$).)*)^\}$/ms
    oneline = ~r/^type #{name} struct\s*\{\s*\}$/m

    cond do
      match = Regex.run(multiline, src, capture: :all_but_first) -> hd(match)
      Regex.match?(oneline, src) -> ""
      true -> nil
    end
  end

  @doc "Every json tag name in the package — the union the UNREAD arm is taken against."
  @spec all_tags(binary) :: MapSet.t()
  def all_tags(src), do: tags(src)

  @doc """
  Every json tag SITE in the package: tag NAME => how many times it is declared.

  `all_tags/1` is this map with the multiplicities thrown away — and throwing
  them away is precisely what made the go-tag floor unable to lose a site. It
  is the SAME `tag_list/1`: same regex, same rejects, same reach, so the site
  scan cannot grow a blind region the name scan does not already have. Any
  divergence between the two is a broken scanner, and the SITE arm asserts
  their key sets are equal for exactly that reason.
  """
  @spec tag_sites(binary) :: %{binary => pos_integer}
  def tag_sites(src), do: src |> tag_list() |> Enum.frequencies()

  defp tags(text), do: text |> tag_list() |> MapSet.new()

  defp tag_list(text) do
    ~r/json:"([^"]*)"/
    |> Regex.scan(text, capture: :all_but_first)
    |> Enum.map(fn [t] -> t |> String.split(",") |> List.first() end)
    # `json:"-"` is an explicit DO-NOT-DECODE (DeployCensus.Raw), not a key.
    |> Enum.reject(&(&1 in ["", "-"]))
  end
end

defmodule BarkparkCloud.PayloadKeySetCensus.Schema do
  @moduledoc """
  The Side-C extractor: the COLUMN names of one Ecto schema, read off the AST of
  the module that declares it — `schema "table" do … end` plus the module's
  `@primary_key` and `@timestamps_opts`.

  Side A (emitted keys) and Side B (Go json tags) share a coordinate system: a
  key is on the WIRE or it is not. A column that no serializer ever writes is in
  NEITHER set, so no arm built from those two inputs can address it. That is not
  a gap in the two arms — it is a class of hole outside their axes, and it is the
  shape of this epic's headline defect: `commit_distance`, `commit_ancestry` and
  `commit_distance_checked_at` were written hourly on prod by
  `UpdateStatusWorker` and read by nobody (dr-w24-s2 has since emitted them),
  and the census was `13 tests, 0 failures` the whole time.

  ## What it collects, and what it refuses

    * `field :name, …` — a column, by its literal atom name.
    * `belongs_to :assoc, Mod` — the FOREIGN KEY column, `foreign_key:` when the
      declaration names one, `<assoc>_id` otherwise. The association itself is
      not a column and is not collected.
    * `timestamps(…)` — expanded against `@timestamps_opts` merged with the
      call's own opts, so `updated_at: false` (PlatformDelivery is append-only)
      does NOT mint a column that does not exist, and a renamed stamp is
      collected under its real name.
    * `@primary_key` — `{:id, :binary_id, autogenerate: true}` yields `id`;
      `@primary_key false` yields none; an absent attribute yields Ecto's default
      `id`. The primary key is a column like any other and a serializer that
      omits it is omitting a column.

  `has_many` / `has_one` / `many_to_many` are IGNORED by name: they are
  associations, not columns, and collecting them would manufacture holes.

  ANYTHING ELSE inside the schema block is REFUSED by name and line rather than
  dropped. A schema whose fields are generated by a comprehension or a custom
  macro cannot be read off the AST, and the failure mode of dropping it silently
  is that the arm under-collects and reports a clean tree — the exact disease
  this file exists to not have. `schema_walker: :broken` neuters this extractor
  the same way `walker: :broken` neuters the Side-A one, so the SCHEMA-side
  anti-vacuity floor can be proven able to lose by the suite itself.
  """

  @type schema :: %{table: binary | nil, fields: MapSet.t(), unresolvable: [binary]}

  @doc "The columns one module's `schema` block declares."
  @spec fields(binary, keyword) :: schema
  def fields(path, opts \\ []) do
    ast = ast(path, opts)

    case blocks(ast) do
      [] ->
        %{table: nil, fields: MapSet.new(), unresolvable: ["#{path}: no `schema \"…\" do` block"]}

      [{table, body}] ->
        {fields, refusals} = declared(statements(body), path, ts_opts(ast))

        %{
          table: table,
          fields: MapSet.union(fields, pk_column(ast)),
          unresolvable: Enum.reverse(refusals)
        }

      many ->
        %{
          table: nil,
          fields: MapSet.new(),
          unresolvable: [
            "#{path}: #{length(many)} schema blocks in one module — the pair is ambiguous"
          ]
        }
    end
  end

  defp ast(path, opts) do
    if Keyword.get(opts, :schema_walker, :ok) == :broken do
      Code.string_to_quoted!("nil")
    else
      path |> File.read!() |> Code.string_to_quoted!()
    end
  end

  defp blocks(ast) do
    {_, acc} =
      Macro.prewalk(ast, [], fn
        {:schema, _, [table, [{:do, body}]]} = node, acc when is_binary(table) ->
          {node, [{table, body} | acc]}

        node, acc ->
          {node, acc}
      end)

    Enum.reverse(acc)
  end

  defp declared(stmts, path, ts_opts) do
    Enum.reduce(stmts, {MapSet.new(), []}, fn stmt, {set, refusals} ->
      case stmt do
        {:field, _, [name | _]} when is_atom(name) ->
          {MapSet.put(set, Atom.to_string(name)), refusals}

        {:belongs_to, _, [assoc, _mod | rest]} when is_atom(assoc) ->
          {MapSet.put(set, foreign_key(assoc, rest)), refusals}

        {:timestamps, _, args} ->
          {MapSet.union(set, stamps(ts_opts, args)), refusals}

        {assoc, _, _} when assoc in [:has_many, :has_one, :many_to_many] ->
          {set, refusals}

        other ->
          {set,
           [
             "#{path}:#{line_of(other)} unreadable schema declaration: #{summary(other)}"
             | refusals
           ]}
      end
    end)
  end

  defp foreign_key(assoc, rest) do
    rest
    |> Enum.find_value(fn
      kw when is_list(kw) -> Keyword.get(kw, :foreign_key)
      _ -> nil
    end)
    |> case do
      nil -> "#{assoc}_id"
      fk when is_atom(fk) -> Atom.to_string(fk)
    end
  end

  defp stamps(ts_opts, args) do
    inline = Enum.find(args, &Keyword.keyword?/1) || []
    opts = Keyword.merge(ts_opts, inline)

    [inserted_at: :inserted_at, updated_at: :updated_at]
    |> Enum.flat_map(fn {key, default} ->
      case Keyword.get(opts, key, default) do
        false -> []
        name when is_atom(name) -> [Atom.to_string(name)]
      end
    end)
    |> MapSet.new()
  end

  defp ts_opts(ast) do
    {_, acc} =
      Macro.prewalk(ast, [], fn
        {:@, _, [{:timestamps_opts, _, [kw]}]} = node, acc when is_list(kw) -> {node, [kw | acc]}
        node, acc -> {node, acc}
      end)

    case acc do
      [kw] -> if Keyword.keyword?(kw), do: kw, else: []
      _ -> []
    end
  end

  defp pk_column(ast) do
    {_, acc} =
      Macro.prewalk(ast, [], fn
        {:@, _, [{:primary_key, _, [val]}]} = node, acc -> {node, [val | acc]}
        node, acc -> {node, acc}
      end)

    case acc do
      [false] -> MapSet.new()
      [{:{}, _, [name | _]}] when is_atom(name) -> MapSet.new([Atom.to_string(name)])
      # No `@primary_key` at all: Ecto's default is an `id` column.
      [] -> MapSet.new(["id"])
      _ -> MapSet.new(["id"])
    end
  end

  defp statements({:__block__, _, stmts}), do: stmts
  defp statements(expr), do: [expr]

  defp summary({name, _, _}) when is_atom(name), do: "#{name}/?"
  defp summary(other), do: Macro.to_string(other)

  defp line_of({_, meta, _}) when is_list(meta), do: meta[:line] || 0
  defp line_of(_), do: 0
end

defmodule BarkparkCloud.PayloadKeySetCensusTest do
  @moduledoc """
  THE PAYLOAD KEY-SET CENSUS — bidirectional, and able to lose in BOTH
  directions (deploy-reliability charter D165).

  Keys land on one side of the wire and are dropped by the other, repeatedly and
  undetectably, because neither side can see the other:

    * Elixir emits a key nobody decodes → `json.Unmarshal` drops it in silence.
    * Go declares a field nobody emits  → it decodes to its zero value forever.
      `internal/cli/cloud_deploy_census_cmd.go` branches on
      `census.TerminalFailureRate == nil`, and cloud/ emits `terminal_failure_rate`
      ZERO times — so the `bp cloud deployments` headline is PERMANENTLY on its
      "this control plane sends no terminal-row rate" arm, and no test can tell
      that from a genuinely older control plane.

  So this file reads BOTH trees and edits NEITHER. It reports; it does not
  repair. Widening a serializer to make it green would be the census fixing its
  own measurement — the shape that stops being an instrument.

  ## The three arms

    * UNREAD  — a key `cloud/` emits that matches NO `json:` tag anywhere in
      `internal/cloudclient/**`. Taken against the PACKAGE-WIDE union, not the
      paired struct, because "read by nobody" is the honest claim; a key decoded
      by a neighbouring struct is read.
    * OFF-STRUCT — a key `cloud/` emits that SOME struct in the package declares
      but its OWN paired struct does not (dr-w23-s6). This is the gap the UNREAD
      arm creates by design: the union answers "does anything read this name",
      and `json.Unmarshal` answers "does THIS struct read it" — so a name shared
      with an unrelated struct greened four keys on `SiteDeployment` while the
      wide deploy page could not print one of them. Disjoint from UNREAD by
      construction (`UNREAD = emitted - all`; `OFF-STRUCT = (emitted AND all) -
      own`), so one defect never reds both arms.
    * PHANTOM — a tag the PAIRED decoder declares that its own emitter never
      emits. Per-struct on purpose: a phantom is a decoder lying about ONE
      payload, and a union would launder it away.

  ## The third arm (dr-w24-s4)

    * UNSERIALIZED — a COLUMN of the pair's declared Ecto schema that its own
      serializer never writes. Side A and Side B share one coordinate system (a
      key is on the wire or it is not), so a column no serializer emits is in
      NEITHER input set and no arm built from those two can address it. This
      epic's headline defect was exactly that shape: `commit_distance`,
      `commit_ancestry` and `commit_distance_checked_at` were written hourly on
      prod and read by nobody, and this file was `13 tests, 0 failures`
      throughout. Side C named all three — and then dr-w24-s2 EMITTED them in
      the same wave, so the arm refused until their allowlist rows were deleted
      and `@schema_unserialized_floor` fell 26 -> 23. The hole it was built to
      find is closed. It has since closed a SECOND one it was not built for:
      `suspended_at`, the billing-suspension stamp, was written on every
      suspension and emitted by no serializer, so a reader could say a box was
      suspended and why but never SINCE WHEN — and the console papered over the
      gap with `sub.current_period_end`, a future renewal day rendered as a past
      suspension day. cch-w54-bl wired it into `barkpark_json/6`, the arm
      refused until its allowlist row died, and the floor fell 25 -> 24.

  A GREEN SCHEMA ARM DOES NOT MEAN THE WIRE IS CONNECTED, and the counterexample
  is RE-MEASURED here rather than carried. When Side C was written the example
  was `PlatformDelivery` itself — schema, serializer, two routes, and `grep -rn
  'platform_deliver' internal/` EMPTY, a producer with no reader. THAT ONE
  CLOSED: dr-w26-s3 landed `internal/cloudclient/deliveries.go` and
  `internal/cli/cloud_deliveries_cmd.go` and the same grep returns 16 hits today,
  which is why the pair now carries `go: "PlatformDelivery"` instead of
  `go: nil`.

  THE LIVE ONE, MEASURED ON THIS TREE, IS ONE LEVEL WORSE. `queued_self_seconds`
  (and its two siblings `queued_pickup_seconds`, `queued_stall_seconds`) is a
  column Side C scores GREEN — `platform_delivery.ex` casts it (:144), declares
  it (:173), validates it (:249) and `to_json/1` emits it (:452), Go decodes it
  and `cloud_deliveries_cmd.go` renders it. And NOTHING EVER WRITES A VALUE:
  `grep -rn queued_self_seconds cloud/lib | grep -v platform_delivery.ex` is
  EMPTY, so the column is always NULL and the terminal renders a hole where the
  unowned queue stall should be. Every arm in this file is green on it, because
  every arm in this file measures SHAPE and none measures a PRODUCER. Read a
  green Side C as "no column is stranded in the table", never as "the wire
  works", and never as "the number means something".

  Both arms are pinned by a committed allowlist split into RULED RECONCILED and
  KNOWN OPEN, with a reason per entry. The split is not cosmetic: blessing
  today's divergence wholesale as "reconciled" is how a census becomes a
  changelog. Set EQUALITY is asserted in both directions, so a new divergence
  reds AND an allowlist entry that stopped diverging reds.

  ## WHAT THIS CENSUS ACTUALLY BLOCKS — measured, not assumed

  This file lives under `cloud/**`, so it runs in the Cloud gate, which is one
  of the four REQUIRED contexts. The interesting question is which PRs it can
  stop, and the honest answer is wider than this slice's own brief believed.

  RE-DERIVED on this tree (dr-w23-s6), because the brief asserted the opposite
  and a coverage claim nobody re-measures is how a census starts flattering
  itself. The Cloud gate's dispatcher resolves its path verdict through
  `scripts/cloud-path-escape-check.sh --match cloud`, whose `CLOUD_PATHS`
  carries `internal/**` — not merely `internal/cloudclient/**`. Run against that
  script directly:

      internal/cli/cloud_site_cmd.go  -> cloud=true
      cloud/lib/foo.ex                -> cloud=true
      docs/INDEX.md                   -> cloud=false   (the discriminating control)

  So an `internal/cli`-ONLY PR DOES dispatch the Cloud suite and this census
  DOES block it. The brief's premise — "a PR that adds a dark instrument ONLY
  under `internal/cli/**` trips ZERO required gates (D391)" — was true when D391
  was measured and is STALE today; `CLOUD_PATHS` was widened to `internal/**`
  since. The docs-only control is quoted beside the other two on purpose: a
  matcher that answered `true` for everything would satisfy the first two lines
  and prove nothing.

  WHAT IT STILL DOES NOT COVER, stated so the paragraph above is not read as a
  bigger claim than it is: a change that touches NEITHER `internal/**` NOR
  `cloud/**` — a pure `js/`, `web/` or `docs/` PR — dispatches `cloud=false`,
  and nothing here runs. This census's subject matter is the Elixir/Go wire, so
  that is the correct scope rather than a hole; it is written down because the
  difference between "does not apply" and "silently skipped" is the whole
  business of this file.

  ## SCOPE (dr-w27-s2)

  The `PlatformDelivery.to_json/1` pair and the RENDER arm below own
  **PlatformDelivery ONLY**.

  `dr-w23-s6-register-per-struct-unread` has since LANDED, and took the
  per-struct arm as the OFF-STRUCT arm above — generalised across every pair
  rather than added as a second SiteDeployment-shaped special case, which is why
  it replaced the two hardcoded D260 spot-guards instead of joining them.

  Its render half is a GO test (`TestSiteStatusRendersTheBuildIdentity` in
  `internal/cli/cloud_site_cmd_test.go`), asserted on rendered bytes, NOT an
  entry in the RENDER arm below — deliberately. That arm scans one reader file
  for `d.<Field>`, and its honesty is asymmetric; the four keys it would have
  covered are better served by a test that drives real wire bytes through the
  real decoder into the real renderer. The wider decoded-but-unrendered
  population for `SiteDeployment` (measured at 65, not the 18 a name-matching
  probe reports) is filed separately and is NOT closed here.

  ## The RENDER arm's BOUND, stated up front rather than discovered later

  DECODING IS NOT RENDERING. A field can be declared, decoded and never printed,
  and every arm above would stay green — the census's own subject matter one hop
  further along. The arm below therefore scans
  `internal/cli/cloud_deliveries_cmd.go` for `d.<Field>` / `page.<Field>` and
  reports what is decoded but never reaches a human.

  IT IS A TEXT SCAN, and its honesty is ASYMMETRIC: reliable about ABSENCE (no
  mention at all means the field truly cannot reach the render), OPTIMISTIC
  about PRESENCE. A mention inside a dead branch, behind a receiver bound to
  another variable name, or in a comment counts as "rendered". It is a tripwire
  for silence, never a proof of output — the proof of output is a rendered-BYTES
  assertion in Go (`TestCloudDeliveriesRollbackVerdictReachesTheHuman`), which
  is what actually holds what a human reads.

  What it found at its first cut (dr-w27-s2), since repaired by
  dr-w27-bl-decoded-but-never-rendered-sha: `PlatformDelivery.SHA`,
  `DeliveriesPage.SHA` and `DeliveriesPage.Limit` were decoded and never
  printed — the render printed the sha the CALLER ASKED FOR in its header and
  never the sha each row carries, so it never demonstrated that the rows it
  printed were the sha you asked for. The reader now opens every row with
  `d.SHA` and renders the filter echo and page limit, so the declared set below
  is empty; this arm stays to red the day any decoded field goes silent again.

  It reads `internal/cloudclient/` through a `"../../../internal/cloudclient"`
  literal, which `scripts/cloud-path-escape-check.sh` resolves as a repo-root
  read of the Cloud suite. That ratchet FAILS unless `internal/cloudclient/**`
  is in `CLOUD_PATHS` — so a Go-only edit to `client.go` cannot skip the gate
  that checks it.
  """

  use ExUnit.Case, async: true

  alias BarkparkCloud.PayloadKeySetCensus.Extract
  alias BarkparkCloud.PayloadKeySetCensus.Go

  alias BarkparkCloud.PayloadKeySetCensus.Schema

  @router Path.expand("../../lib/barkpark_cloud/web/router.ex", __DIR__)
  @ledger Path.expand("../../lib/barkpark_cloud/deploy_ledger.ex", __DIR__)
  @platform_delivery Path.expand("../../lib/barkpark_cloud/platform_delivery.ex", __DIR__)
  @cloudclient Path.expand("../../../internal/cloudclient", __DIR__)
  @deliveries_reader Path.expand("../../../internal/cli/cloud_deliveries_cmd.go", __DIR__)

  @barkpark_schema Path.expand("../../lib/barkpark_cloud/registry/barkpark.ex", __DIR__)
  @deployment_schema Path.expand("../../lib/barkpark_cloud/registry/deployment.ex", __DIR__)

  # The censused pairs: one Elixir serializer, one Go decoder. `nested` selects a
  # nested literal map inside the entry's payload (`pressure`, `window`), which
  # is its own contract with its own struct.
  #
  # `schema:` is the SIDE-C declaration, and it is DECLARED PER PAIR, never
  # auto-discovered (charter D426). Pointed at the tree this would be 28 Ecto
  # schemas and 252 `field :` declarations, i.e. an allowlist nobody reads over
  # tables no wire was ever meant to carry. A pair without a `schema:` simply has
  # no Side C — `census/3`, `rate/2` and `site_row/2` are query PROJECTIONS, not
  # tables, and naming a table for them would be a guess.
  #
  # `go: nil` is likewise a declaration, not an omission — a pair may legitimately
  # have a Side C and no Side B, and the Go-side arms then skip it through
  # @wire_pairs below rather than reporting its columns as false UNREAD keys.
  # RE-MEASURED ON THIS TREE (the reland of dr-w24-s4): NO pair is `go: nil` any
  # more. `PlatformDelivery.to_json/1` carried `go: nil` when Side C was written,
  # on the measurement `grep -rn 'platform_deliver' internal/` -> EMPTY. That is
  # FALSE today: dr-w26-s3 landed `internal/cloudclient/deliveries.go` and
  # `internal/cli/cloud_deliveries_cmd.go`, and the same grep now returns 16 hits
  # across three files. So the crown's two halves are ONE pair carrying BOTH a
  # `schema:` and a `go:`, not two rows sharing a name — the filter below is kept
  # because the declaration must stay possible, not because anything uses it.
  @pairs [
    %{
      name: "barkpark_json/6",
      file: @router,
      entry: {:barkpark_json, 6},
      schema: @barkpark_schema,
      go: "Barkpark"
    },
    %{
      name: "barkpark_json/6 pressure",
      file: @router,
      entry: {:barkpark_json, 6},
      nested: "pressure",
      go: "Pressure"
    },
    # dr-w15-s5. `merge_capability/2` emits a NESTED node exactly as
    # `merge_pressure/2` does, so the top-level `site_deploy` key alone would
    # leave the node's interior (`configured`, `runner_alive`, `reported_at`)
    # crossing the language boundary with nothing checking it — and
    # `reported_at` is ALREADY a tag name in the package (Pressure), so the
    # file-global union would launder it. This pair makes the PHANTOM/UNREAD
    # arms bite `SiteDeployCapability` itself.
    %{
      name: "barkpark_json/6 site_deploy",
      file: @router,
      entry: {:barkpark_json, 6},
      nested: "site_deploy",
      go: "SiteDeployCapability"
    },
    %{
      name: "site_deployment_json/3",
      file: @router,
      entry: {:site_deployment_json, 3},
      schema: @deployment_schema,
      go: "SiteDeployment"
    },
    # `also` names the OTHER emitters of one decoder's payload. The wire shape a
    # Go struct decodes is not always one function: W15 S3 emits `delivery` in
    # `Web.Router.deploy_census_json/2`, which wraps `census/3` at the ONLY place
    # the census escapes Elixir, because the delivery estimator is a second
    # grouped read and folding it into `census/3` would put a censoring policy
    # inside a counter. Without this, the census would call a key it can see on
    # the wire a PHANTOM — measuring its own bound rather than the payload.
    %{
      name: "DeployLedger.census/3",
      file: @ledger,
      entry: {:census, 3},
      also: [{@router, {:deploy_census_json, 2}}],
      # dr-w18-bl-route-added-keys-escape-the-census. `also:` reaches a NAMED
      # wrapper; `scope` is written by no named function at all — the TEAM route
      # `Map.put`s it inline, and that is the only route a real token can reach.
      # So the key the CLI renders on every live call was a PHANTOM on this
      # census's books (allowlisted KNOWN OPEN, now deleted), and a fake key
      # added beside it changed nothing: measured before the fix, 43 tests /
      # 0 failures with `Map.put(:dr_w18_fake_route_key, 1)` in the route.
      route: {@router, :get, "/v1/deploy-ledger/census"},
      go: "DeployCensus"
    },
    %{
      name: "DeployLedger.census/3 window",
      file: @ledger,
      entry: {:census, 3},
      nested: "window",
      go: "DeployCensusWindow"
    },
    %{name: "DeployLedger.rate/2", file: @ledger, entry: {:rate, 2}, go: "DeployRate"},
    # dr-w18-s2. The per-site row was an INLINE anonymous fn inside
    # `site_rows/2` — a wire shape this census structurally could not walk, so
    # `DeployCensusSite` was paired with NOTHING and a key added to (or dropped
    # from) the site row diverged from its decoder in silence. Extracting a
    # named single-clause `site_row/2` is what makes the pair possible at all.
    %{
      name: "DeployLedger.site_row/2",
      file: @ledger,
      entry: {:site_row, 2},
      go: "DeployCensusSite"
    },
    # dr-w34-s1, and the D260 blind spot is at its structural MAXIMUM here: every
    # name on this row — `site_id`, `name`, `slug`, `environment`,
    # `never_covered` — ALREADY exists as a json tag somewhere in
    # internal/cloudclient. So the file-global UNREAD arm and the exact
    # `@go_tag_pinned` would BOTH stay green with `DeployCoverageSite` declared
    # carrying no fields at all: the control plane would emit the full named
    # tail, `encoding/json` would drop every name on the floor, and nothing in
    # this file could say so. The pair is what makes the PHANTOM arm bite the
    # struct itself; `coverage_site_row/1` is a named single-clause producer for
    # the same reason `site_row/2` is one — an inline fn in the fold above it is
    # a wire shape this census cannot walk.
    %{
      name: "DeployLedger.coverage_site_row/1",
      file: @ledger,
      entry: {:coverage_site_row, 1},
      go: "DeployCoverageSite"
    },
    # dr-w27-s2. The CROWN's own wire, and the pair that was missing while this
    # epic's flagship record drifted: `to_json/1` emitted FIFTEEN keys and
    # `cloudclient.PlatformDelivery` pinned THIRTEEN, so `previous_sha` and
    # `transition` — the rollback verdict — were dropped by `json.Unmarshal` in
    # silence. Two exact pins existed and both stayed green because neither
    # crossed the language boundary: Elixir pinned 15 against a hand-written
    # literal, Go pinned 13 against a fixture. This row is the only assertion in
    # the tree that reads BOTH ends, and it types no key list at all.
    #
    # SIDE C RIDES THIS SAME ROW (dr-w24-s4). `PlatformDelivery.to_json/1` is the
    # platform-delivery row's real serializer — NOT `delivery_json/1`, which is
    # the NOTIFICATIONS delivery serializer one file over. See the MIS-PAIR
    # tripwire below: pairing this schema to that serializer manufactures ten
    # holes out of eleven columns.
    %{
      name: "PlatformDelivery.to_json/1",
      file: @platform_delivery,
      entry: {:to_json, 1},
      schema: @platform_delivery,
      go: "PlatformDelivery"
    }
  ]

  # The two WIRE arms (UNREAD, PHANTOM) and the emitted pin run over the pairs
  # that HAVE a Go decoder. That is EVERY pair on this tree, so `@emitted_pinned`
  # below is untouched and still means what it meant: the population the WIRE
  # census walks. The filter is kept because `go: nil` must stay declarable —
  # see the note above the list.
  @wire_pairs Enum.filter(@pairs, &Map.get(&1, :go))

  # Side C runs over the pairs that declare a schema.
  @schema_pairs Enum.filter(@pairs, &Map.has_key?(&1, :schema))

  # ---------------------------------------------------------------------------
  # THE COMMITTED ALLOWLIST — `{payload, arm, key, reason}`, reason REQUIRED.
  # ---------------------------------------------------------------------------
  # RULED RECONCILED: the divergence is understood and intentional. The key has a
  # real consumer that simply is not a Go struct, or a real emitter that is not
  # one of the serializers Side A walks.
  @reconciled [
    {"barkpark_json/6", :unread, "provision_steps",
     "BROWSER-ONLY. The /new page's refresh-durable provisioning narration (dwb-14); app.js reads provision_steps/provision_console at 17 call sites. `bp` narrates provisioning off its own poll, so decoding a live step list into a Go struct would be a SECOND renderer of the same bytes."},
    # `provision_console` LEFT THIS LIST (task-9de1dbcf13951044): Go now decodes
    # it (`cloudclient.Barkpark.ProvisionConsole`) and `bp cloud status` reads ONE
    # line of it, the warm-or-cold line a Hetzner launch writes
    # (internal/cli/cloud/launch_host_line.go). It is not a second console
    # renderer; the browser still owns that.
    {"site_deployment_json/3", :unread, "console",
     "BROWSER-ONLY. gh-5's live build console; the CLI streams its own lines from the deploy stream rather than re-rendering this list."},
    {"barkpark_json/6", :phantom, "team",
     "EMITTED, outside Side A's scope by design. /v1/barkparks Map.put's `team` onto the row in its all_teams? arm (router.ex:2077), i.e. in the ROUTE, not in the base serializer this census walks. The same one-level bound that stops the walk over-collecting a helper's private shapes also makes this key invisible — and `Barkpark.Team` is decoded and read (client_test.go:208), so the read lands."},
    # RULED RECONCILED, dr-w11-payload-divergence-close — the three Personal Dev
    # Fleet keys, moved up from KNOWN OPEN. Their reader is REAL and is a Go
    # struct; it simply lives outside this arm's union root. `bp cloud support`
    # lists /v1/barkparks into its own `supportCPRow` (internal/cli/
    # cloud_support_cmd.go — cited by SYMBOL: the deleted rows cited :1460-1462
    # and the struct had already moved to :1610-1612 when this ruling was
    # written). Widening the root to internal/cli was measured and refused
    # (see the note that stood above these rows: +212 unrelated tag names, each
    # a D260 collision); declaring the three on `cloudclient.Barkpark` as well
    # would be a SECOND decode with no reader — the "closed by silence" shape
    # this split exists to refuse.
    {"barkpark_json/6", :unread, "fleet_role",
     "DECODED AND READ OUTSIDE THE UNION ROOT. `supportCPRow.FleetRole` (internal/cli/cloud_support_cmd.go) decodes it and `bp cloud support` branches on it (`row.FleetRole == \"support\"`) to find the support boxes it enrols, lists and revokes."},
    {"barkpark_json/6", :unread, "fleet_parent_id",
     "DECODED OUTSIDE THE UNION ROOT, by the same `supportCPRow` (FleetParentID). No Go code branches on it today — `resolveParent` picks the parent main by matching a row's URL host, not by this id — so this is decode-only, stated as such, and still a CLI-side decode rather than a missing one."},
    {"barkpark_json/6", :unread, "fleet_token_id",
     "DECODED AND READ OUTSIDE THE UNION ROOT. `supportCPRow.FleetTokenID` is what `bp cloud support` prints as a support box's revocation-token id (the cp-read step's `(token id …)` list) and collects for revocation (`supportTokenIDs`). Not a secret (schema custody note)."}
  ]

  # KNOWN OPEN: a real hole. Every reason names the tracker. Do NOT move a row up
  # to RECONCILED to make a red go away — the whole point of the split is that
  # "we decided this is fine" and "nobody has looked" are different sentences.
  @known_open [
    # ELEVEN ROWS CLOSED, THREE MOVED UP (dr-w11-payload-divergence-close, the
    # tracker every one of them named). Deleted because the key is now DECODED
    # by `internal/cloudclient` — and each has a render in `bp`, since a decode
    # nobody reads is the silence this split refuses:
    #
    #   barkpark_json/6 :unread  region, server_type      -> Barkpark.Region/ServerType;
    #                                                         `bp cloud status -o json`
    #   barkpark_json/6 :unread  unreachable_count,       -> *int / bool; the DETAIL of a
    #                            unreachable_notification_sent  degraded/unreported row
    #                                                         ("N consecutive missed health
    #                                                         checks · unreachable alert sent")
    #   barkpark_json/6 :unread  autoupdate_triggered_at  -> *string; the UPDATE cell reads
    #                                                         "updating → <latest>" over the
    #                                                         cached verdict, as the console does
    #   barkpark_json/6 :unread  custom_host              -> -o json `custom_host`
    #   pressure        :unread  req_per_s, p95_ms        -> Pressure.ReqPerS/P95Ms; req/s
    #                                                         rides beside the 5xx rate (D103),
    #                                                         p95 in -o json (D131: never a fence)
    #   site_deployment_json/3 :unread preview_host,      -> SiteDeployment.PreviewHost/URL;
    #                                  preview_url           a live preview names ITS url
    #
    # and one PHANTOM closed from the decoder side:
    #
    #   site_deployment_json/3 :phantom runtime_target    -> SiteDeployment.RuntimeTarget
    #                                                         DELETED. The plane derives it
    #                                                         from site.kind inside
    #                                                         `Sites.Deploy` and sends it only
    #                                                         to the BOX; no deployment row
    #                                                         ever carried it.
    #
    # Every deletion was forced, not chosen: the "no longer unread/phantom" arm
    # reds on a row whose key stopped diverging, and `@go_tag_pinned` moved in
    # the same commit. The fleet_* rows moved to @reconciled with a ruling.
    # THE `suspended_at` ROW IS GONE (task-85c531c2adbf0dff, the tracker the
    # deleted row itself named). It read:
    #
    #   {"barkpark_json/6", :unread, "suspended_at", "…the billing-suspension
    #    stamp is EMITTED since cch-w54-bl and decoded by nobody…"}
    #
    # cch-w54-bl put the key on the wire and was fenced to cloud/, so it filed
    # that KNOWN OPEN row rather than smuggling a Go edit past its scope. The
    # Go edit is now IN THIS COMMIT: `internal/cloudclient/client.go`'s
    # `Barkpark` struct declares `SuspendedAt *string json:"suspended_at"`
    # beside `Suspended` and `SuspendedReason`, and `bp cloud status` renders
    # the day (DETAIL cell `since <day>`, `-o json` key `suspended_at`) with a
    # nil rendered as an explicit em dash and NO json key.
    #
    # THE TWO EDITS ARE ONE COMMIT BY CONSTRUCTION, not by discipline: this arm
    # refuses BOTH halves alone. Leaving the row after the decoder lands reds as
    # "no longer unread (allowlisted but now decoded — DELETE the allowlist
    # row)", which is how this deletion was measured rather than assumed. The
    # Go-tag floor above moves 379 -> 380 in the same commit for the same one
    # tag.
    # THE THREE FLEET ROWS SAID SOMETHING FALSE (corrected by hand, dr-w27-s2).
    # They read as "decoded by NOBODY", and all three are decoded today by
    # `internal/cli/cloud_support_cmd.go:1460-1462`, which declares
    # json:"fleet_role" / "fleet_parent_id" / "fleet_token_id" on its own support
    # row. What is true is narrower: no CLIENT struct decodes them, because this
    # arm's union root is `internal/cloudclient` ONLY.
    #
    # WIDENING THE ROOT TO internal/cli WAS CONSIDERED AND REFUSED, MEASURED on
    # this branch (2 non-test files -> 103): the union grows 245 -> 457 tag
    # names, +212 exactly, and buys precisely THESE THREE allowlist flips. Every
    # one of those 212 unrelated names multiplies charter D260's collision blind
    # spot, which is not theoretical here — the UNREAD arm greens a key the
    # moment ANY name in the union matches it, on a struct that need not decode
    # the payload at all. And it would NOT have greened the finding this slice
    # exists for: no non-test file under internal/cli declares json:"previous_sha"
    # or json:"transition" either (`grep -rn 'json:"previous_sha"' internal/cli`
    # returns nothing), so the rollback verdict stays newly-unread under the
    # widened union too. Three correct sentences cost less than 212 blind spots.
    #
    # THOSE THREE ROWS ARE NOW @reconciled (dr-w11-payload-divergence-close) —
    # the refusal above IS the ruling: a real Go reader outside the root is a
    # reconciled divergence, not an open hole. The reasons there cite the
    # reader by symbol (`supportCPRow`), because the :1460-1462 anchor above
    # had already rotted to :1610-1612.
    # DELETED (task-62ed247e1dd0b960's sibling, the CLI half of the node-slot row —
    # site-spawner-backlog-node-deployment-slot-surfacing): the two `:unread` rows for
    # `slot` / `health_exit_code`. Both said "the PRODUCER half only … declares no Slot
    # at all", and both are now false: `internal/cloudclient.SiteDeployment` declares
    # `Slot string json:"slot,omitempty"` and `HealthExitCode *int
    # json:"health_exit_code"`, so the "no longer unread" arm reds on an allowlist row
    # whose key IS decoded — the rows must go. The `*int` the deleted row DEMANDED is
    # what landed: 0 is the SUCCESS code, so an `int` (or an `omitempty`) would erase
    # every passing health check. Edited from the CLI lane under the same fence
    # exception the failure_code/failure_message deletion above took: the REQUIRED
    # Cloud gate couples this register to the Go json tags, so the edit cannot ride a
    # follow-up PR.
    # DELETED (site-spawner node slot truth): `{"site_deployment_json/3", :phantom,
    # "port"}`. `SiteDeployment.Port` decoded to 0 forever because `deployments`
    # had no `port` column at all — the one router.ex emitted was the SITE
    # serializer's. The column now exists and `deployment_json/1` emits it, so
    # the hole is CLOSED and the row must go: the "no longer phantom" arm reds on
    # an allowlist row whose key is emitted.
    # DELETED (dr-w15-s3-followup-decode-refusal-phase, the CLI half of
    # dr-w15-s3-emit-the-two-corpses): the `:unread` row for `refusal_phase`. It
    # said the key was "NOT yet in `bp cloud site status`" and that the slice was
    # "fenced out of internal/cloudclient"; both are now false.
    # `internal/cloudclient.SiteDeployment` declares `RefusalPhase *string
    # json:"refusal_phase"` and `siteDeploymentMap` writes `refusal_phase` onto
    # the `-o json` envelope, so the "no longer unread" arm reds on an allowlist
    # row whose key IS decoded — the row must go. The `*string` the deleted row's
    # producer DEMANDED is what landed: the producer never coerces a non-refusal
    # row to "start", and a plain `string` would decode that null to "" and lose
    # the distinction the producer spent a comment defending.
    #
    # Edited from the CLI lane under the same fence exception the
    # failure_code/failure_message and slot/health_exit_code deletions below and
    # above took: the REQUIRED Cloud gate couples this register to the Go json
    # tags in both directions, so the deletion cannot ride a follow-up PR.
    # dr-w21-bl-route-decision-reaches-no-plane (charter D608): the two ROUTE
    # keys. `deployment_json/1` emits them in the same commit that declares the
    # columns — the whole finding is that the arm decision was durable and
    # unreadable, so leaving the columns off the wire would have moved the
    # silence one layer along rather than ending it. The Go reader is NOT in this
    # PR: `internal/cloudclient` is a different fence, and `bp cloud site status`
    # gaining a route line is its own slice. These rows carry that debt, and the
    # "no longer unread" arm will demand their deletion the day
    # `SiteDeployment.RouteStatus` is declared.
    {"site_deployment_json/3", :unread, "route_status",
     "dr-w21-bl-route-decision-reaches-no-plane emits it (charter D608: ROUTE is a SIBLING channel, never a stage). No Go reader yet — internal/cloudclient is outside this PR's fence; the follow-up declares SiteDeployment.RouteStatus as *string and DELETES this row."},
    {"site_deployment_json/3", :unread, "route_detail",
     "dr-w21-bl-route-decision-reaches-no-plane emits it alongside route_status. Box-authored free text (same class as a stage's `detail`). No Go reader yet, same fence, same follow-up."}
    # DELETED (task-62ed247e1dd0b960, the CLI half of task-f156b5e43bfbfe91): the two
    # `:unread` rows for `failure_code` / `failure_message`. `internal/cloudclient.
    # SiteDeployment` now declares both as `*string`, so the "no longer unread" arm
    # reds on an allowlist row whose key is decoded — the rows must go. Edited from
    # the cli lane under a fence exception: the REQUIRED Cloud gate couples this
    # register to the Go json tags, so the edit cannot ride a follow-up PR.
    # ── RULING SUPERSEDED, in the ONE place it named as its own successor
    # (dr-w18-bl-route-added-keys-escape-the-census). The wave-14 ruling
    # (dr-w14-s6 followup, criterion 3, 2026-08-23) held that route ENVELOPES
    # stay out of this census, on the ground that "a scanner over macro-generated
    # route bodies is a DIFFERENT instrument with its own false-positive class",
    # and explicitly deferred the class-level fix to THIS row rather than to an
    # envelope reader. The fix honours that objection instead of overruling it:
    # there is no scanner. A route is read only where a pair DECLARES one
    # (`route:` on the pair, the same declared-not-discovered rule `schema:`
    # lives under, charter D426), only its `json(conn, 200, ...)` arms are read,
    # and the payload goes through the SAME one-level `resolve_result/5` a clause
    # result goes through — so a red here still means what it meant. The
    # undeclared envelopes the ruling was actually about (`next_cursor` and
    # friends) name no pair and are still out, exactly as it ruled.
    #
    # The row that stood here was `{"DeployLedger.census/3", :phantom, "scope"}`
    # and it is DELETED IN THE SAME COMMIT as the `route:` declaration, because
    # the "no longer phantom" arm reds on an allowlist row that stopped
    # diverging — the same coupling that forced `delivery`'s deletion in W15 S3.
    # `scope` was never a dead key: the TEAM route `Map.put`s it and `bp` renders
    # it on every live call. What was dead was the census's ability to SEE it. ──
  ]

  # MERGE RESOLUTION (wave-18 review, dr-w18-s2 rebased onto origin/main).
  # Two rows that existed on ONE side each are deliberately absent above, and
  # each absence is a deletion the merge OWES rather than a row lost in a
  # conflict:
  #
  #   - `{"DeployLedger.rate/2", :phantom, "basis"}` — s2 threads `basis`
  #     through `rate_basis/3` as a REAL argument, so the tag stopped
  #     diverging. Keeping the row would red the "no longer phantom" arm.
  #     s2's own commit deleted it; the rebase had to re-apply that deletion
  #     over main's copy of the row.
  #   - `{"DeployLedger.census/3", :phantom, "delivery"}` — main deleted it in
  #     W15 S3 when the census route began emitting `delivery`. s2 branched
  #     before that and still carried it. Main's deletion wins.
  #
  # `refusal_phase` (main, W15 S3) is KEPT and the five `census/3` `:unread`
  # rows (s2) are ADDED: the union, not either side.

  # MERGE-ORDER NOTE (wave-11 review, proved not predicted). Wave 11's slice
  # `dr-w11-s4-delivery-census-refuses` declares `Delivery *DeployDelivery
  # json:"delivery"` on `DeployCensus` while `census/3` — which this pair censuses
  # and which S4 is fenced out of — emits no `delivery` key, because nothing routes
  # `DeployLedger.delivery/3` yet (filed: dr-w11-s4-followup-emit-delivery-on-route).
  # That is a REAL phantom and this guard is right to catch it: verified by adding
  # the tag to `internal/cloudclient/client.go` on this branch, which reds the
  # PHANTOM arm naming `delivery`, and reverting, which greens it.
  #
  # SETTLED: the Go tag merges as PR #10192, and its `delivery` row is now in
  # @known_open above — added in that same PR, because set equality means the row
  # must not exist a moment earlier than the tag it allows. The reason string this
  # note originally scripted named only the follow-up task, which is NOT enough:
  # "every KNOWN OPEN row names its tracker" matches
  # ~r/dr-w11-payload-divergence-close|PR #\d+/, so the row's reason OPENS with
  # the PR number. A reason that greens one arm by redding another is not a fix.
  #
  # CLOSED, W15 S3. The route emits `delivery` (`Web.Router.deploy_census_json/2`),
  # so the row is DELETED — and it had to be deleted in the same commit as the
  # emit, because the "no longer phantom" arm reds on an allowlist row that
  # stopped diverging. That arm firing is what proved the deletion was owed
  # rather than optional: it is the only reason a reader ever learns that the
  # `d == nil` "NOT MEASURED" arm in `renderDeployDelivery` has stopped being the
  # only arm that executes.

  @allowlist @reconciled ++ @known_open

  # ---------------------------------------------------------------------------
  # THE ANTI-VACUITY FLOORS — the same device CLOUD_ESCAPE_MIN is for the path
  # ratchet, and for the same reason: a walker that silently stopped matching
  # reports "no divergence" and passes, which is clean-looking and completely
  # blind. Both floors are set EQUAL to the measured population, not comfortably
  # under it: the population is small enough that a slack floor would let most of
  # the extractor die unnoticed. A legitimate key change RAISES them in the same
  # commit — and the divergence assertions below red on that change anyway, so
  # the floor can never be the only thing a change has to satisfy.
  #
  # W13 S3: 100 -> 103 emitted, because `deployment_json/1` (which
  # `site_deployment_json/3` pipes through, so the walker follows it) now emits
  # the three deferral columns. The go-tag floor moves 197 -> 218: +3 for this
  # slice's decoder fields, and the other 18 are DRIFT — tags landed in
  # `internal/cloudclient` across earlier waves without the floor following
  # them, which is precisely the slack this comment forbids. Restored to
  # equality, measured, not guessed.
  # W16 S2: 103 -> 108 emitted (census/3 now names live, in_flight, cancelled,
  # residual and live_rate). The go-tag floor moves 218 -> 221, and the arithmetic
  # is the point: FIVE keys were added to DeployCensus, FOUR of them as new Go
  # fields, and the union only grew by THREE — because `in_flight` was already in
  # it, declared by the unrelated `RolloutState`. That one-tag gap IS charter
  # D260, measured on this tree rather than argued.
  #
  # W15 S3, landing AFTER W16 S2 (this branch rebased onto it): +1 `delivery`
  # (the census route's wrapper, walked through the census pair's `also`) and +1
  # `refusal_phase` on `deployment_json/1`. The post-union value is MEASURED on
  # the merged tree — floor raised to 999 and the failure's own count read back —
  # never the arithmetic 108+2, because the two slices touch the same walker and
  # only the walker can say whether their key sets overlap. The go-tag floor does
  # NOT move: this slice writes no Go, and `refusal_phase` is deliberately UNREAD
  # for now (allowlisted above) — but the go-tag floor DOES move, 221 -> 222, and
  # not because of this slice: `internal/cloudclient` is byte-identical to
  # origin/main on this branch (`git diff origin/main -- internal/cloudclient/`
  # is empty), so 222 is MAIN'S OWN population and 221 was one tag of slack that
  # landed without the floor following it. Restored to equality, measured.
  #
  # POST-UNION, measured on the rebased tree with both floors probed at 999:
  # "only 110 emitted key(s) collected" and "only 222 json tag(s) found".
  #
  # W18 S2: MEASURED by the 999-technique (set both to 999, read the two
  # refusal lines, commit the numbers they printed) — never derived from a field
  # count. The arithmetic guess is wrong in both directions here: this slice
  # adds SEVEN emitted census keys but the emitted total also gains the whole
  # `site_row/2` pair, and it adds ZERO go tags because it emits no Go at all
  # while `live`, `total_sites` and friends are either already declared or not
  # yet declared anywhere.
  #
  # AND BOTH ARE NOW `==`, NOT `>=`. origin/main committed 221 against a real
  # population of 222 — one tag of SLACK, minted by this epic's own #10474,
  # whose `json:"last_deployment"` was the one new name not already in the
  # union and passed silently because `>=` cannot see a population that GREW.
  # Equality turns "remember to bump the floor" from a convention into a red.
  #
  # W18 REVIEW, POST-REBASE: s2 measured 121 on ITS base (which predated main's
  # W15 S3 `refusal_phase` and `delivery` keys), so 121 is stale by
  # construction and under `==` it reds LOUDLY rather than passing — the
  # intended behaviour of the `>=` -> `==` change, and the reason the builder
  # stamped this as a merge hazard. RE-MEASURED here on the rebased tree by the
  # same 999-technique, never by adding s2's delta to main's number: both floors
  # set to 999, and the two refusal lines printed "123 emitted key(s)
  # collected" and "222 json tag(s) found". 123 is neither main's 110 + s2's
  # delta nor s2's 121 — the arithmetic guess would have been wrong in both
  # directions, which is exactly why the technique is measurement.
  #
  # W19 S1 (this branch merged with origin/main): the go-tag floor moves
  # 222 -> 225, MEASURED off the `==` refusal's own count ("225 json tag(s)
  # found in internal/cloudclient, floor is EXACTLY 222") on the merged tree,
  # never by arithmetic. The arithmetic guess is 222+5=227 and it is WRONG:
  # this branch declares FIVE new json tag names on the census decoders
  # (scope, team, site_ids, registered_sites, registered_sites_population),
  # but `Go.all_tags/1` is a file-GLOBAL union of NAMES, so a name already
  # declared anywhere in client.go adds nothing. Counted against
  # origin/main's copy of the file: `team` was already there (2 sites) and
  # `scope` was already there (1 site); `site_ids`, `registered_sites` and
  # `registered_sites_population` are new names. The union therefore grows by
  # THREE. Note which two rode free — it is NOT the pair a reader would
  # guess, which is the whole reason this number is measured and not derived.
  # The emitted floor does NOT move: this branch writes no serializer.
  # W24 S2 (commit distance reaches the CLI): `barkpark_json/6` gains THREE keys
  # (commit_distance, commit_ancestry, commit_distance_checked_at) and
  # `cloudclient.Barkpark` gains the three matching json tags. Every number below
  # RE-MEASURED by the 999-technique on this branch — the four refusals printed
  # "126 emitted key(s) collected", "228 json tag(s) found", "left: 45" and
  # "left: 59" — never by adding 3 to main's numbers. That the arithmetic happens
  # to agree here is a coincidence of these three names being new EVERYWHERE
  # (Go.all_tags/1 is a file-global union of NAMES, so a name already declared
  # anywhere in client.go would have ridden free, as `team` and `scope` did in
  # W19 S1). MERGE HAZARD, unchanged: these floors are `==`, so any other PR that
  # also moves them must be re-measured after this one lands, not summed with it.
  # W26 S3 (the deliveries reader lands, decoding main's REAL 13-key wire shape):
  # the go-tag floor moves 228 -> 243, MEASURED by the 999-technique on THIS
  # merged tree — both floors set to 999 and the refusal printed "243 json tag(s)
  # found in internal/cloudclient, floor is EXACTLY 999". It was NOT computed as
  # 228 + 12, and that guess would have been wrong: the guess is off by three
  # BOTH ways at once. `Go.all_tags/1` is a file-GLOBAL union of tag NAMES over
  # internal/cloudclient/*.go, so `sha`, `count`, `scope`, `limit`, `target` and
  # friends were already declared by unrelated structs and ride free, while
  # deliveries.go contributes two structs' worth of genuinely new names
  # (delivering_run_id, first_seen_at, merged_at, queued_seconds and the three
  # queued_*_seconds, build_seconds, serving_since, carried, recorded_at,
  # deliveries). Which names ride free is not the set a reader would guess, which
  # is the whole reason this number is measured and never derived. The emitted
  # floor does NOT move: this slice writes no serializer, it reads one.
  # MERGE HAZARD, unchanged: these floors are `==`, so any other PR that also
  # moves them must be re-measured after this one lands, never summed with it.
  # W27 S2 (the CROWN's own wire joins the census): the emitted floor moves
  # 126 -> 141 and the go-tag floor 243 -> 245, BOTH re-measured by the
  # 999-technique on this branch — floors set to 999, the two refusals printed
  # "141 emitted key(s) collected" and "245 json tag(s) found in
  # internal/cloudclient" — and neither is arithmetic. The emitted number is the
  # one a reader would get wrong: `to_json/1` emits fifteen keys, but eleven of
  # them (`sha`, `target`, `carried`, `merged_at`, the four queued_*/build
  # clocks, `serving_since`, `first_seen_at`, `recorded_at`) are names the other
  # censused serializers ALREADY emit — and the floor is a SUM OF PER-PAIR SET
  # SIZES, not a union, so the whole fifteen counts here while the go-tag union
  # gains only the two names that are new package-wide. That the go-tag delta
  # happens to equal the two fields added is a coincidence of `previous_sha` and
  # `transition` being new EVERYWHERE in internal/cloudclient; `team` and
  # `scope` rode free in W19 S1 and `sha`/`count`/`limit` rode free in W26 S3.
  # MERGE HAZARD, unchanged: these floors are `==`, so any other PR that also
  # moves them must be re-measured after this one lands, never summed with it.
  #
  # W28 S4 (`deferral_wait` joins the census, and internal/cloudclient DECODES
  # it): the emitted floor moves 141 -> 142 and the go-tag floor 245 -> 255,
  # BOTH re-measured by the 999-technique on this branch — floors set to 999,
  # the two refusals printed "142 emitted key(s) collected" and "255 json tag(s)
  # found in internal/cloudclient". Neither is arithmetic. The emitted delta is
  # ONE because `census/3` gained a single top-level key; the node's inner keys
  # live in `deferral_wait/2`, which is not a censused serializer entry point.
  # The go-tag delta is TEN because `DeployDeferralWait` and its three
  # companions declare `deferral_wait`, `covered`, `pending`, `unreadable`,
  # `outcome`, `outcomes`, `population`, `unresolved`, `unresolved_fraction` and
  # `oldest_pending_seconds` as names new PACKAGE-WIDE; the sixteen other tags on
  # those structs (`clock`, `basis`, `as_of`, `label`, `count`, `quantile`,
  # `seconds`, `sample`, `headroom`, `min_sample`, `refused`, `reason`, `p50`,
  # `p95`, `max`, `deferred`) ride free on the delivery census's union. The
  # decoder is the POINT and not an afterthought: a wait number no reader decodes
  # is a number nobody reads, which is the disease this epic exists to cure.
  #
  # dr-w34-s1 (the coverage envelope names its sites, and states its covering
  # bound): the emitted floor moves 144 -> 149 and the go-tag floor 264 -> 268,
  # BOTH re-measured by the 999-technique ON THIS BRANCH — floors set to 999, the
  # two refusals printed "149 emitted key(s) collected, floor is EXACTLY 999" and
  # "268 json tag(s) found in internal/cloudclient, floor is EXACTLY 999".
  # NEITHER was computed by adding a delta to 144 or to 264, and the two deltas
  # are different numbers for structural reasons: the emitted floor gains the
  # NEW PAIR'S WHOLE ROW WIDTH (five keys — `site_id`, `name`, `slug`,
  # `environment`, `never_covered`) because `total_emitted/1` is a SUM of
  # per-pair set sizes and not a union, while the go-tag union gains only the
  # FOUR names that are new package-wide (`covering_bound`,
  # `never_covered_sites`, `never_covered_sites_total`,
  # `never_covered_sites_truncated`) — every field on `DeployCoverageSite`
  # itself already existed as a tag elsewhere, which is precisely why that
  # struct needed the pair and its own per-struct assertions in
  # internal/cli/cloud_deploy_census_cmd_test.go. `census/3`'s own top-level key
  # set is UNCHANGED: the new keys are inside `coverage_cohorts/2`, which is not
  # a censused entry point.
  #
  # MERGE HAZARD, restated because three open PRs (#10811, #10129 and #10086 —
  # the last adds one tag, `details`, and is CCH-owned) also touch
  # internal/cloudclient: whichever of them lands second must RE-MEASURE both
  # floors by this same technique. Summing deltas is how an `==` pin ships wrong.
  #
  # RE-MEASURED on the wave-35 rebase (this branch merged with main at
  # 4b5d802a1d): the 999-technique printed "149 emitted key(s) collected, floor
  # is EXACTLY 999" and "268 json tag(s) found in internal/cloudclient, floor is
  # EXACTLY 999" — both floors HOLD across the merge, measured, not derived.
  #
  # #10086's re-land (the typed CloudRefusal decoder) is the PR the merge hazard
  # above named, and it landed second: the go-tag floor moves 268 -> 269 and the
  # emitted floor HOLDS at 149. Re-measured on this branch merged with main, with
  # the scanner this file defines run against internal/cloudclient — 269 tags,
  # and the set difference against origin/main's own package is exactly ONE name,
  # `details`. Not summed, not predicted: the comment above forecast one tag and
  # the measurement agreed, which is a check on the forecast and not a substitute
  # for it. The delta is one and not four because `CloudRefusal` decodes
  # `reason`, `required` and `scope` under names already declared elsewhere in
  # internal/cloudclient, so only `details` is new PACKAGE-WIDE. The emitted
  # floor does not move because this slice writes no Elixir serializer — it reads
  # a refusal `cloud/` already emits, which is the whole point of the pair.
  #
  # D863 (`bp cloud site create` renders the readable-types menu) moves the
  # go-tag floor 269 -> 271; the emitted floor HOLDS at 149. Measured the same
  # way as the `details` delta above, and with the same nuance: the diff adds
  # THREE tag lines to internal/cloudclient (`type`, `count,omitempty`,
  # `readable_types`) but the set difference against origin/main's own package is
  # exactly TWO names — `readable_types` and `type` — because `count` is already
  # declared elsewhere in the package. Removals: none (main 269, branch 271, no
  # name lost). The emitted floor does not move because this slice writes no new
  # Elixir serializer: it renders a menu `cloud/` already emits, which is again
  # the point of the pair.
  #
  # dr-w23-s4 (the deploy census renders its coalesced-attempt gauge) is the PR
  # the merge hazard above named by number, and it landed after every delta
  # listed here. The go-tag floor moves 271 -> 273 and the emitted floor HOLDS
  # at 149 — BOTH re-measured by the 999-technique on this branch merged with
  # main, never summed with the 225 -> 227 figure this slice measured against its
  # own older base. That older number is stale by construction: it was taken
  # before `deferral_wait`, the coverage envelope, `details` and `readable_types`
  # moved the same union, which is precisely the failure mode the hazard note
  # warns about. The slice declares SIX new json tag lines —
  # `coalesced_attempts` on `DeployCensus` plus `value`, `refused`, `reason`,
  # `since` and `basis` on the new `DeployCoalescedAttempts` — and the union
  # grows by TWO (the 999-technique printed "273 json tag(s) found in
  # internal/cloudclient, floor is EXACTLY 999" and "149 emitted key(s)
  # collected"), because the refusal shape is deliberately the same shape a
  # `DeployRate` refusal already declares. The emitted floor does not move: this
  # slice writes no Elixir serializer, it DECODES one `cloud/` already emits.
  #
  # THE CO-EDIT IS NOT OPTIONAL. `coalesced_attempts` was a KNOWN OPEN :unread
  # row above; the moment a Go field declares it, the census's "no longer unread
  # — DELETE the allowlist row" arm reds. That arm is DESIGNED to force this
  # co-edit in the same commit, and a Go-only PR never runs the Cloud job, so
  # deferring it would have merged green and reddened main.
  # NAMED `_pinned`, NOT `_floor`, AND THE RENAME IS THE POINT. Both are asserted
  # with `==` (:1274 and :1341 below), so neither is a lower bound and calling
  # them floors invited exactly one wrong repair: convert to `>=` and call it a
  # cleanup. THE `==` IS LOAD-BEARING IN BOTH DIRECTIONS — fewer means the
  # SCANNER broke, more means a key landed unannounced — and `>=` has already
  # been tried and already let a defect through: #10474 shipped one tag of
  # slack under it, which the refusal at :1341 still records. `@corpus_floor`
  # below keeps its name because it IS a `>=` ratchet.
  # 151 -> 152: `runaway_procs` joined merge_pressure/2 — the box's long-running
  # ORPHANED processes, the one pressure key that answers WHO is spending the box
  # rather than HOW MUCH (the 2026-08-06 guerrilla runaway).
  #
  # 152 -> 157 (dr-w12-s8): census/3 gains `terminal_failure_rate`,
  # `deferred_total`, `abandoned` and `abandoned_unreadable`; site_row/2 gains
  # `terminal_failure_rate`. FIVE, not four — the pin is a SUM OF PER-PAIR SET
  # SIZES, so the same name emitted by two pairs counts twice here even though it
  # is one name in the Go union below (which moves by three). MEASURED by the
  # 999-technique on this branch, never summed: both pins set to 999 and the two
  # refusals printed "157 emitted key(s) collected" and "289 json tag(s) found in
  # internal/cloudclient".
  #
  # 158 -> 159 (cch-w54-bl): `barkpark_json/6` gains `suspended_at`, the
  # billing-suspension stamp that every suspension wrote and no serializer
  # emitted. ONE name on ONE pair, so this pin and the two barkpark-family pins
  # below all move by exactly one and the Go-tag floor does not move at all (no
  # Go struct decodes it yet — see its :unread row). MEASURED by the
  # 999-technique on this branch: the refusal printed "159 emitted key(s)
  # collected", never derived from the diff.
  #
  # 159 -> 161 (dr-bl-w5-failed-slot-unit-is-invisible): `merge_pressure/2` gains
  # `slot_units` and `slot_units_truncated` — the box's blue/green SYSTEMD UNIT
  # state, which no field on this payload could express. TWO names on ONE pair,
  # so the two barkpark-family pins below move by two as well. Unlike
  # `suspended_at` above, the Go-tag floor DOES move here, by NINE: the pair's
  # own two names plus the seven the `SlotUnit` row declares
  # (`unit`, `active_state`, `sub_state`, `result`, `main_pid`,
  # `exec_main_status`, `state_since`) — all nine new to
  # `internal/cloudclient`, so `@go_tag_sites` does not move at all. MEASURED by
  # the PIN CO-EDIT arm's own expression on this tree ("159 -> 161"), never
  # derived from the diff.
  #
  # 161 -> 162 (dr-w22-bl): `barkpark_json/6` gains `git_commit_first_seen_at` —
  # SINCE WHEN the box has served the sha beside it — and `cloudclient.Barkpark`
  # gains the matching json tag in the SAME commit, so no :unread row is needed
  # and none is added.
  #
  # THIS NOTE HAS BEEN RE-MEASURED TWICE, and the two stale numbers it replaced
  # are left on the record deliberately. It first read "159 -> 160"; the space
  # residual (#14795) then merged and moved the Go-tag baseline under it, and the
  # slot units (#14886) moved THIS pin 159 -> 161. Neither older number was ever
  # added to — every value here comes from the PIN CO-EDIT arm on the tree that
  # actually merges. That is not diligence for its own sake: this file's header
  # says an `==` pin ships wrong when deltas are summed, and this branch is now
  # the worked example, twice over.
  #
  # WHY THE TWO BARKPARK-FAMILY COUNTS MOVE TOGETHER FOR THIS KEY, where the slot
  # units moved only one: `git_commit_first_seen_at` lands in the BASE MAP
  # LITERAL, which BOTH walkers reach. `slot_units` lands in `merge_pressure/2`,
  # whose `when is_map(payload)` clause is exactly what the blind walker drops.
  # Same file, same run, opposite cases — which is the whole reason the pair is
  # two attributes. The INVARIANT the arm checks (`seeing - blind == 14`) is
  # untouched by either.
  #
  # WHY THE GO DELTA IS ONE: `Go.all_tags/1` is a file-GLOBAL union of tag NAMES,
  # so a name already declared anywhere in `internal/cloudclient` rides free.
  # `git_commit_first_seen_at` is new PACKAGE-WIDE — `grep -rn
  # git_commit_first_seen_at internal/` was empty before this branch — at exactly
  # one declaration site, so `@go_tag_sites` does not move.
  #
  # WHY @schema_unserialized_floor DOES NOT MOVE: the column is emitted in the
  # SAME commit that declares it, so it is never a hole. A serializer-less
  # version of this change would have moved that floor 24 -> 25, which is the arm
  # doing its job.
  #
  # MERGE HAZARD, restated because it has already fired on this branch twice:
  # these are `==` pins. Any PR that also moves them must RE-MEASURE after this
  # one lands, never sum with it.
  # 162 -> 165 (site-spawner node slot truth, PRODUCER half, PR #15095):
  # `deployment_json/1` — which `site_deployment_json/3` pipes, so the walker
  # follows it — gains `slot`, `port` and `health_exit_code`. `@go_tag_pinned` did
  # not move IN THAT SLICE, and the reason was structural rather than lucky: it
  # wrote no Go at all (the reader was the CLI half of a split row, fenced out of
  # `internal/`), and `Go.all_tags/1` counts names in that SOURCE. The three keys
  # landed on the wire in three different states, which is why one of them deleted
  # an allowlist row and two of them added one: `port` was already declared by
  # `SiteDeployment.Port` and decoded to 0 forever (a PHANTOM — row deleted
  # below), while `slot` and `health_exit_code` were declared nowhere in the
  # package and were therefore new :unread rows.
  # MEASURED by the PIN CO-EDIT arm on that branch, which printed `162 -> 165` after the rebase onto the slot_units pin above;
  # that the arithmetic happens to agree is the coincidence the comment above
  # warns about, not the method.
  #
  # THAT PARAGRAPH IS HISTORY NOW, AND THE SENTENCE IT USED TO END ON WAS FALSE
  # WITHIN A DAY. It read "`slot` and `health_exit_code` are declared nowhere in
  # the package (`grep -rn 'json:\"slot' internal/cloudclient` is empty)" in the
  # PRESENT tense, and the CLI half
  # (site-spawner-backlog-node-deployment-slot-surfacing) declared both:
  # `SiteDeployment.Slot` (`json:"slot,omitempty"`) and
  # `SiteDeployment.HealthExitCode` (`*int`, `json:"health_exit_code"`). The two
  # `:unread` allowlist rows are DELETED above, and that grep now returns a hit.
  # Corrected rather than left standing, because a census file's whole value is
  # that its prose can be believed: a comment asserting a guarantee that no longer
  # holds is the same defect #16647 landed to kill.
  # `@emitted_pinned` does NOT move for the CLI half — it writes no serializer.
  # 165 -> 166 (dr-w10-s1, the deploy verdict): `barkpark_json/6` gains ONE key,
  # `deploy_rate` — the per-box deploy vital `DeployLedger.box_rates/3` puts on
  # the fleet row so `bp cloud status` can stop printing `ok` for a box failing
  # 46.28% of its terminal deploys. ONE key, not six: `merge_deploy_rate/2`
  # emits a single nested node exactly as `merge_pressure/2` does, and the
  # walker counts the map key, not the node's interior. The serializer's arity
  # moved 5 -> 6 in the same change (the fifth prefetch argument), which is why
  # every `barkpark_json/5` name in this file is now `/6`.
  # 168 -> 169 (dr-w22-s5): `census/3` gains ONE top-level key, `box_door`. The
  # node's seven inner keys live in `box_door/1`, which is not a censused
  # serializer entry point, so they do not move this pin — they move
  # `@ast_blind_paths` instead. MEASURED by the PIN CO-EDIT arm on this tree
  # ("@emitted_pinned 168 -> 169"), never summed with an earlier delta.
  # 169 -> 170 (dr-w16-s3-followup-class-vocabulary-unreachable): `census/3`'s
  # top-level map gains ONE key, `vocabulary`. The node's three inner keys are
  # written by the `vocabulary/0` helper and are invisible to this source-reading
  # census — they are named by the EVALUATED register below and counted in
  # `@ast_blind_paths`. MEASURED by the PIN CO-EDIT arm on this tree
  # ("@emitted_pinned 169 -> 170"), never summed with an earlier delta.
  # 170 -> 171 (dr-w33-bl): `census/3` gains ONE top-level key,
  # `abandoned_basis` — the three labels (which basis measured it, how much is
  # historical, how much the backfill wrote) that `abandoned`, an integer, cannot
  # carry. ONE key, not four: `abandoned_basis/1` returns a single flat STRING,
  # so the walker counts one map key and there is no interior to move
  # `@ast_blind_paths` (which is why the vocabulary delta above moved it and this
  # one does not). RE-MEASURED by the PIN CO-EDIT arm on the tree REBASED onto
  # #17317 ("@emitted_pinned 170 -> 171") — never summed with the pre-rebase
  # delta, which was measured against a main that had not yet grown `vocabulary`.
  # 171 -> 172 (dr-w29-bl-serving-since-has-no-basis-column): `to_json/1` on
  # PlatformDelivery gains ONE key, `serving_since_basis` — WHICH CLOCK produced
  # that row's `serving_since` (process_start on the cp leg, an upper bound a
  # bare restart moves forward; deploy_flip_mtime on the instance leg, the flip
  # instant). This branch's own +1, and ONLY +1: `to_json/1` gains a single flat
  # STRING key, no interior node.
  # RE-MEASURED 2026-09-10 by the PIN CO-EDIT arm on THIS tree merged with
  # origin/main at ff214d4faabd74d14e20ff3efc75419625f1a151
  # ("@emitted_pinned 171 -> 172"). The pre-merge
  # measurement said 170 -> 171 and is VOID: it was taken against a main that had
  # not yet grown `abandoned_basis` (#17352). Never summed with that delta.
  # 172 -> 174 (dr-w21-bl-route-decision-reaches-no-plane, charter D608):
  # `deployment_json/1` — which `site_deployment_json/3` pipes, so the walker
  # follows it — gains `route_status` and `route_detail`, the box's ROUTE arm
  # decision. TWO keys, not one: they are independently nullable (a status with
  # no sentence is a real shape), exactly as `port` can stand while `slot` is
  # nil. `@go_tag_pinned` does NOT move — this PR writes no Go at all, which is
  # why both keys land as new `:unread` allowlist rows above rather than riding
  # free on the file-global NAME union. MEASURED by the PIN CO-EDIT arm on this
  # tree ("@emitted_pinned 172 -> 174"), never summed with an earlier delta.
  # 174 -> 175 (dr-w18-bl-route-added-keys-escape-the-census). EXACTLY ONE key,
  # and it is not a new emit: `scope` has ridden the team census route since
  # dr-w18-s1. What moved is what the walker can SEE — the census pair now
  # declares `route: {@router, :get, "/v1/deploy-ledger/census"}`, so the two
  # keys that route `Map.put`s join the emitted set. The delta is +1 and not +2
  # because `delivery` was ALREADY in the union through the pair's `also:`
  # wrapper, which is the one measurement that decides this number: the two
  # emitters overlap, and only the walker could say by how much. The go-tag pins
  # do not move at all — this change writes no Go, and `DeployCensus.Scope` has
  # been declared since the slice that emitted it.
  # dr-w16-bl-live-per-attempt-reaches-the-site-owner: `site_row/2` gains
  # `live_rate`, the per-site live-per-attempt node the site owner's own
  # team-scoped census read now carries. ONE new serializer key, so
  # `@emitted_pinned` moves 175 -> 176 and `@go_tag_pinned` does NOT move at all
  # — `live_rate` was already a NAME in `internal/cloudclient` (DeployCensus
  # declares the fleet-level one), which is precisely why the per-site field had
  # to be declared on `DeployCensusSite` itself: the file-global union is blind
  # to it and `json.Unmarshal` would have dropped the per-site key on the floor.
  # MEASURED by the PIN CO-EDIT arm on this tree ("@emitted_pinned 176 emitted
  # key(s) collected, the PIN is EXACTLY 175"), never summed with an earlier
  # delta. `@ast_blind_paths` moves 172 -> 179: the AST census sees the
  # `live_rate` KEY on `site_row/2` but not the seven keys inside the
  # `rate_basis/3` node it calls, exactly as it already cannot see
  # `sites[].failure_rate.*`.
  # 176 -> 180 (dr-w15-s5, the site-deploy capability): `merge_capability/2`
  # puts ONE top-level key, `site_deploy`, on `barkpark_json/6` (+1), and the
  # new nested pair "barkpark_json/6 site_deploy" makes the node's THREE inner
  # keys — `configured`, `runner_alive`, `reported_at` — part of the walked
  # population (+3), exactly as the pressure pair does for its vitals. MEASURED
  # by the PIN CO-EDIT arm on this branch off origin/main 70e354593
  # ("@emitted_pinned 176 -> 180"), never summed.
  # 180 -> 181 (task-92b443a2c78a914f, a failed self-update's phase + tail): `barkpark_json/6` emits ONE new
  # top-level key, `update_last_failure` (the mirrored failed run). MEASURED by
  # the PIN CO-EDIT arm on this branch off origin/main ("180 -> 181").
  # 181 -> 184 (task-9d72b5f86487cf9b, automatic service restarts):
  # `merge_pressure/2` gains `service_restarts`, `service_restarts_count` and
  # `service_restarts_window_s`. MEASURED by the PIN CO-EDIT arm on this branch
  # off origin/main ("181 -> 184").
  # 184 -> 185 (task-7cafe3817d21eda6, decision 0011): `barkpark_json/6` emits
  # ONE new top-level key, `latest_release_commit`. MEASURED by the PIN
  # CO-EDIT arm ("184 -> 185").
  @emitted_pinned 185
  # dr-w24-bl-truncated-census-flag-has-no-reader (2026-08-23): the four census/3
  # keys that were KNOWN OPEN :unread rows — `total_sites`, `truncated`,
  # `completeness` and `boundaries` — finally have Go readers, so their four
  # allowlist rows are DELETED below and the go-tag floor moves 289 -> 300.
  # MEASURED by the 999-technique on this branch — pin set to 999 and the
  # refusal printed "300 json tag(s) found in internal/cloudclient" — never
  # summed. ELEVEN new names for FOURTEEN new tag sites: `total_sites`,
  # `truncated`, `completeness`, `boundaries` on DeployCensus; `audited`,
  # `accounted`, `unaccounted`, `balanced` on the new DeployCensusCompleteness;
  # `subject`, `instant` on the new DeployCensusBoundary — while `reason`
  # (8 -> 9 sites), `source` (2 -> 3) ride free on the name union and `method`
  # crosses INTO the site register at x2 (Completeness.Method +
  # Boundary.Method), all three read off the register test's own delta listing
  # on this branch. The emitted floor does NOT move: this slice writes no
  # Elixir serializer — it declares readers for keys `census/3` already emits,
  # which is the whole point of the pair.
  # 275 -> 279: internal/cloudclient gained `runaway_procs` on Pressure plus the
  # RunawayProc row it decodes (`pid`, `elapsed_s`, `command`). FOUR, not five:
  # `cpu_percent` was already a name here (Pressure's host-CPU vital), so the new
  # per-process declaration rides free on the NAME union and moves the SITE
  # register below instead.
  #
  # 279 -> 286: the HOST-SPACE report reached an eye. `bp cloud instance top`
  # now renders per-box disk, so internal/cloudclient decodes it: `MetricsSpace`
  # (`root`, `journal_bytes`, `db_size`, `top_relations`, `sites`,
  # `reported_at`), `MetricsSpaceRoot` (`used_bytes`, `total_bytes`),
  # `MetricsSpaceSites` (`dir`, `bytes`, `top`, `count`), plus
  # `MetricsResult.Space` (`space`) and `MetricsLatest.Cores` (`cores`) — the
  # core count being decoded as the has-it/hasn't-sent-it discriminator for an
  # absent report. FOURTEEN new SITES, SEVEN new NAMES: `root`,
  # `journal_bytes`, `used_bytes`, `dir`, `top`, `cores` and `space` are new
  # vocabulary here, while `db_size`, `reported_at`, `top_relations`,
  # `total_bytes`, `bytes`, `count` and `sites` were already declared elsewhere
  # in the package and so ride free on the NAME union — they move the SITE
  # register below instead, four of them by crossing INTO it. 286 measured by
  # the 999-technique on this tree, never summed.
  #
  # 286 -> 289 (dr-w12-s8): DeployCensus gains `deferred_total`, `abandoned` and
  # `abandoned_unreadable`. `terminal_failure_rate` also lands on
  # DeployCensusSite in this slice and moves this pin by NOTHING — the name was
  # already declared on DeployCensus, so it rides free on the NAME union and
  # moves the SITE register below instead, crossing INTO it at 2. That is charter
  # D260's shape and the exact reason the register exists. Measured by the
  # 999-technique on this branch, never summed.
  #
  # 301 -> 302 (dr-w31-fu-agency-reaches-the-cli, PR #13359): DeployLedger has
  # emitted `agency` (who a failure class accuses — box / site / ambiguous) on
  # every class row since dr-w31 landed on the Cloud side, and until this slice
  # `DeployCensusClass` never declared the tag — `json.Unmarshal` dropped it
  # silently, so the CLI could decode the class but never who it blames. ONE
  # new name, ONE new site: `agency` was not previously declared anywhere else
  # in the package, so it does not cross into the SITE register below — the
  # SITE partition test's expected total moves by exactly 1 alongside this pin,
  # never independently. Measured by the 999-technique on this branch (pin set
  # to 999, refusal printed "302 json tag(s) found in internal/cloudclient"),
  # never summed.
  #
  # 302 -> 303 (ssw8-surface-the-create-binding-verdict, PR #14610): the create
  # ENVELOPE gained a decoder. `POST /v1/sites` has always answered 201 with the
  # control plane's own create-time read of the bound type under a TOP-LEVEL
  # `content_binding` key beside `site`, and `CreateSpawnSite` decoded into an
  # anonymous `struct { Site SpawnSite }` — so the verdict was thrown away at the
  # door and an unverified create printed the same confident line as a bound one.
  # `SpawnSiteCreated` now names it. ONE new NAME, `content_binding`, declared
  # nowhere else in the package, so it does not cross into the SITE register
  # below and the partition total moves by exactly 1 alongside this pin. The four
  # fields of the new `ContentBinding` struct — `status`, `doc_type`, `count`,
  # `detail` — are names this package ALREADY declares, so they ride free on the
  # NAME union and move four ROWS of the register instead, crossing no class
  # boundary. `site` does NOT move (7 both sides): the anonymous struct's
  # `json:"site"` was REPLACED by `SpawnSiteCreated.Site`, not added to.
  # Measured by the scanner's own expression on the MERGED tree (names 302 ->
  # 303, sites 561 -> 566), never summed.
  # dr-bl-w7 (the space residual): 303 -> 313. TEN names land at once, all on
  # the two structs that finally give `bp` a reader for the space payload's
  # consumer roots — which this package decoded NONE of before, so the CLI could
  # not name what was eating a box's disk while the rows sat in the database.
  #
  #   MetricsSpace                — consumer_roots
  #   MetricsSpaceConsumerRoot    — path, degraded, degraded_count, excluded_reason
  #   MetricsSpaceResidual        — of_bytes, measured_bytes, counted_roots,
  #                                 excluded_roots, pg_source
  #
  # The other EIGHT tags those two structs declare are names this package
  # ALREADY had — `status`, `bytes` (x2 each), `count`, `top`, `reason`,
  # `residual` — so they ride free on the NAME union and move ROWS of the site
  # register below instead, crossing no class boundary. That is the merge hazard
  # the register's own header warns about, and it is why 18 new tag SITES show
  # up as only 10 new NAMES.
  #
  # Measured by the scanner's own expression on this tree (names 303 -> 313,
  # sites 566 -> 584), never summed.
  # dr-bl-w5-failed-slot-unit-is-invisible: 313 -> 322, on top of the space
  # residual's baseline directly above (this branch rebased onto it). NINE new
  # names land in `internal/cloudclient`: `slot_units` + `slot_units_truncated`
  # on `Pressure`, and the seven of the `SlotUnit` row it points at — `unit`,
  # `active_state`, `sub_state`, `result`, `main_pid`, `exec_main_status`,
  # `state_since`.
  #
  # This is the D260 blind spot NOT biting, and it is bought rather than lucky:
  # the timestamp field is called `state_since` and not `since` PRECISELY because
  # `since` is already declared in this package. Had it been `since`, the name
  # would have ridden free on the NAME union, `@go_tag_pinned` would not have
  # moved, and `json.Unmarshal` would have dropped the field in silence — the
  # exact laundering the register's header warns about, one line from the block
  # above where it is warned about again.
  #
  # So all nine are new NAMES at one site each and `@go_tag_sites` does not move.
  # 322 is MEASURED by the PIN CO-EDIT arm on the MERGED tree (all four scalars
  # probed at 999 in one run), never the arithmetic 313 + 9. That it AGREES with
  # the arithmetic is the measurement's answer, not its premise: the two slices
  # touch the same scanner and only the scanner can say their name sets are
  # disjoint. `@emitted_pinned` and both barkpark-family pins came back
  # UNCHANGED across the same rebase — the space residual added Go tags and no
  # emitted key, so its baseline moved only the one pin it said it moved.
  #
  # dr-w22-bl (git_commit_first_seen_at): 322 -> 323, and the site total
  # 593 -> 594. On top of the slot units'
  # baseline directly above (this branch rebased onto it, and onto the space
  # residual before that). ONE new name in `internal/cloudclient`,
  # `git_commit_first_seen_at` on `cloudclient.Barkpark`, at ONE declaration
  # site, so `@go_tag_sites` does not move and the site total moves by one.
  #
  # THE NUMBER THIS BRANCH FIRST MEASURED WAS 304, AND IT WAS HONEST AND WRONG.
  # It was measured against a base where this pin read 303; #14795 moved that to
  # 313 and #14886 to 322 while this branch sat open. Each rebase re-ran the
  # 999-technique rather than adding one to the newest baseline. The arithmetic
  # happens to agree this time — one genuinely new name is one — but agreement is
  # the measurement's ANSWER, not its premise: only the scanner can say whether a
  # name is new package-wide, and the block above records `state_since` being
  # renamed precisely because `since` would have ridden free.
  #
  # The refusals on THIS tree printed "323 json tag(s) found in
  # internal/cloudclient" and "594 tag site(s) found", and the PIN CO-EDIT arm
  # named four moved pins in one run. `@schema_field_floor` (104) and
  # `@schema_unserialized_floor` (24) were NOT among them — neither #14795 nor
  # #14886 adds a barkparks column, so this branch's schema deltas stand
  # unchanged on top of both.
  # #16101 (bp cloud instance top renders pressure + space): internal/cloudclient
  # gained the `pressure` block decoders (MetricsPressure / MetricsPressureSignal)
  # — seven new json tag NAMES (323 -> 330) at one site each, and three names
  # that were declared once and now twice (`pressure`, `state`, `unit`) plus
  # `value` 4 -> 5, so the SITE register below moves by four rows as well.
  # Measured by this file's own arms on the rebased tree (their printed
  # right-hand column), never summed.
  # 330 -> 335 (dr-w10-s1): `BoxDeployRate` lands in internal/cloudclient with
  # five NEW json tag names — `sites_deploying`, `box_caused`, `absorption`,
  # `deploy_rate` and `rate` — measured by this file's own arm, never summed.
  # 335 -> 336 (dr-w11): `SpawnSite.PublishTrigger` adds ONE new json tag name,
  # `publish_trigger` — the derived "does a content publish reach this site at
  # all" verdict. It is a NEW name in the package (no other struct declares it),
  # so the floor moves and the multiplicity register does not. Measured by this
  # file's own arm's printed right-hand column, never summed.
  # 338 -> 340 (site-spawner-backlog-node-deployment-slot-surfacing, the CLI half of
  # the node-slot row): `internal/cloudclient.SiteDeployment` declares `Slot`
  # (`json:"slot,omitempty"`) and `HealthExitCode` (`*int`,
  # `json:"health_exit_code"`), closing the two `:unread` rows deleted from the
  # allowlist above. MEASURED by the 999-technique on THIS tree — the pin set to 999
  # and the refusal read back verbatim, "340 json tag(s) found in
  # internal/cloudclient, the PIN is EXACTLY 999" — never as 338 + 2. That the
  # arithmetic agrees here is a property of both names being new PACKAGE-WIDE
  # (`Go.all_tags/1` is a file-GLOBAL union of NAMES, so a name already declared by
  # any struct in the package rides free, as `team` and `scope` did in W19 S1 and
  # `sha`/`count`/`limit` did in W26 S3), not evidence that summing is the method.
  # `@go_tag_sites` does NOT move and that is MEASURED, not assumed: the SITE
  # register arm (`actual == @go_tag_sites`) stayed GREEN across this change, which
  # is the arm saying no name's multiplicity moved — both new names land at exactly
  # one declaration site. The partition arm's own count on this tree is 626 sites,
  # which 340 - 114 + 400 reproduces.
  # MERGE HAZARD, unchanged: these are `==` pins. Any other PR that also moves them
  # must RE-MEASURE after this one lands, never sum with it.
  # cli/sites-logs (task-6fde506907675a07): internal/cloudclient/site_build_log.go adds 12 tag names (340 -> 352) with
  # `SiteBuildLogRecord` — available, box_error, box_log_state, box_status,
  # evicted_at, exit_code, journal_command, log_bytes, log_path, log_state,
  # record, unit_name. The struct's other 14 tags already existed as names
  # package-wide and land entirely in the SITE register below.
  # 352 -> 359 (dr-w22-s5): `DeployBoxDoor` and `DeployBoxDoorStatus` declare
  # NINE json tag lines and the NAME union grows by SEVEN — `box_door`,
  # `refusals`, `cause_keyed`, `unkeyed`, `by_status`, `predicate` and
  # `cause_predicate`. `basis`, `status` and `count` were already declared
  # elsewhere in the package, so they ride free on the name union and move the
  # SITE register below instead. MEASURED by the PIN CO-EDIT arm on this tree
  # ("@go_tag_pinned 352 -> 359"), never derived from the diff.
  # 359 -> 362 (dr-w16-s3-followup-class-vocabulary-unreachable):
  # `DeployVocabulary` declares four tags and THREE of them are new NAMES
  # (`deferred_classes`, `not_attempted_classes`) plus the field that carries
  # the node (`vocabulary`). The fourth, `classes`, already existed on
  # `DeployCensus`, so it rides free on the NAME union and moves the SITE
  # register instead. MEASURED by the PIN CO-EDIT arm ("@go_tag_pinned 359 ->
  # 362"), never derived from the diff.
  # 362 -> 363 (dr-w33-bl): `DeployCensus` declares ONE new json tag line,
  # `abandoned_basis`, and the name is new package-wide, so it lands on the NAME
  # union rather than on the SITE register (`@go_tag_sites` does NOT move).
  # RE-MEASURED by the PIN CO-EDIT arm on the tree REBASED onto #17317
  # ("@go_tag_pinned 362 -> 363") — the pre-rebase measurement said 359 -> 360
  # and is void: it was taken against a main without `DeployVocabulary`.
  # 363 -> 364 (dr-w29-bl-serving-since-has-no-basis-column):
  # `cloudclient.PlatformDelivery` declares ONE new tag, `serving_since_basis`,
  # and the name is new to the whole union — no other struct in the tree carries
  # it, so it moves BOTH this pin and one site. This branch's own +1.
  # RE-MEASURED 2026-09-10 by the PIN CO-EDIT arm on THIS tree merged with
  # origin/main at ff214d4faabd74d14e20ff3efc75419625f1a151
  # ("@go_tag_pinned 363 -> 364"). The pre-merge
  # measurement said 362 -> 363 and is VOID: it was taken against a main without
  # `abandoned_basis` (#17352). Never summed with that delta.
  # 364 -> 368 (ssw8-site-doctor, MEASURED 2026-09-10 against origin/main at
  # e741c9a92255adc48cc423f54573f8b82b5c9d9d): `internal/cloudclient/site_doctor.go`
  # declares `SiteDoctorReport` / `SiteDoctorSubstrate`, whose vocabulary is
  # already almost entirely package-wide. FOUR names are new to the whole union
  # — `absent_count`, `repair`, `substrates`, `unknown_count` — so those four move
  # this pin. The other thirteen (`ok`, `checked_at`, `site`, `id`, `slug`, `name`,
  # `kind`, `framework`, `instance`, `key`, `state`, `detail`, `unreadable`) already
  # existed, so they ride free on the NAME union and move the SITE register instead
  # (`@go_tag_sites` below: eleven bumps, plus `checked_at` and `key` BORN into the
  # map at 2 — a name declared once is not in the map at all).
  # RE-MEASURED by the scanner itself, with a CONTROL: the same scan over
  # origin/main alone returns 364, byte-equal to the value this line replaces, so
  # the instrument is known to reproduce the census before it is used to change it.
  # An earlier measurement said 363 -> 367 and is VOID: it was taken against a main
  # 20 commits older, without `serving_since_basis`. Never summed with that delta.
  # 368 -> 369 (#17479 cli/cloudclient-429, MEASURED 2026-09-10T21:35Z against
  # origin/main at a0552783c, i.e. AFTER #17490 landed site_doctor.go): retry.go
  # is the SIXTH non-test source (the 429/Retry-After backoff the control
  # plane's throttle needs). It declares 5 tag sites and exactly ONE new NAME —
  # `retry_after`, at two sites. `error`, `code` and `details` were already in
  # the package vocabulary, so those three sites ride free on the NAME union and
  # land in the SITE register below. CONTROL: the same scan over origin/main
  # alone returns 368, byte-equal to the value this line replaces. Two earlier
  # measurements (363 -> 364, then 368 -> 369 pre-computed at 20:00Z) were
  # re-run, not summed; had #17479 landed BEFORE site_doctor.go the value would
  # have been 365, which is why order-flipped deltas are never added.
  # 369 -> 372 (cli/sites-log-bytes (task-801c6c33769ca01d), MEASURED 2026-09-12 on this branch rebased onto origin/main): site_build_log_bytes.go
  # brings exactly three names the package did not have — `log_scrub` (the
  # scrub generation the recorder stamped), `tail` and `tail_bytes` (the
  # bounded tail the reader may print, and its measured size). The other
  # seventeen tag sites in that file are names already in the union and move
  # the SITE register below instead. CONTROL: the same scan over origin/main
  # alone returns 369, byte-equal to the value this line replaces.
  #
  # 372 -> 373 (dr-w15-s3-followup-decode-refusal-phase). ONE new NAME, ONE new
  # SITE: `SiteDeployment.RefusalPhase` declares `json:"refusal_phase"`, the key
  # `deployment_json/1` has emitted since W15 S3 and no Go struct named — its
  # `:unread` allowlist row is DELETED above in this same commit, because the
  # "no longer unread" arm reds on an allowlisted key that is now decoded.
  #
  # MEASURED, never summed, by replaying `Go.tag_list/1` verbatim (the same
  # `json:"([^"]*)"` scan, comma-split, ""/"-" rejected) over the same
  # `paths/1` file set — the 7 non-test sources of internal/cloudclient — on
  # this tree AND on origin/main's copy of each file:
  #
  #   origin/main : 372 names, 712 sites
  #   this tree   : 373 names, 713 sites
  #   delta       : +1 name `refusal_phase`, no other name's multiplicity moved
  #
  # CONTROL: the origin/main arm of that same scan returns 372, byte-equal to
  # the value this line replaces — so the scan is measuring the population these
  # pins are taken against and not some other file set.
  #
  # `@go_tag_sites` below does NOT move. `refusal_phase` is declared at exactly
  # ONE site, so it belongs to `@go_tag_pinned`'s once-declared class; a row for
  # it here would be a count of 1 and the partition test refuses those by name.
  # The partition still reconstructs: 237 once-declared names + 476 sites of the
  # 136 registered names = 713 = the measured site total.
  #
  # RE-MEASURED ON THE REBASED TREE, not carried forward. The first measurement
  # of this pin was taken against a base 36 commits older, where the same scan
  # read 709 sites and the register held 134 names / 471 sites. Five cli PRs
  # landed under it — at least one of them (#18511) moved `@go_tag_sites`
  # itself — so every number in this block was re-read after `git rebase
  # origin/main` rather than re-applied. The NAME count happens to be unchanged
  # at 372 -> 373, and that coincidence is exactly why it had to be measured
  # again instead of assumed: the SITE total moved by three underneath it while
  # the name floor sat still.
  #
  # `@emitted_pinned` does NOT move either — this slice writes no Elixir
  # serializer. It declares a READER for a key `deployment_json/1` already
  # emits, which is the whole point of the pair.
  # 373 -> 379 (ssw11-bl-no-pat-mint-verb-in-bp). RE-MEASURED ON THE REBASED
  # TREE, not carried forward: the first reading of this slice was taken against
  # a base where this pin still read 372, and #18566 moved it to 373 underneath
  # it — so the delta was re-derived, never re-applied. The new
  # internal/cloudclient/tokens.go declares 13 tag sites carrying 11 names, of
  # which exactly SIX are names the package did not have: `abilities`,
  # `expires_in_days`, `last_used_at`, `pat`, `revoked_at` and `tokens`. The
  # other seven sites are names already in the union and move the SITE register
  # below instead. CONTROL: the same scan with tokens.go excluded returns 373,
  # byte-equal to the value this line replaces.
  # 379 -> 380 (task-85c531c2adbf0dff). `internal/cloudclient/client.go`'s
  # `Barkpark` struct gains ONE tag, `json:"suspended_at"` — the billing
  # suspension stamp `barkpark_json/6` has emitted since cch-w54-bl and no Go
  # struct decoded. `suspended_at` is a name the package did NOT have, so it
  # joins the NAME union and this floor moves by exactly one. It is the same
  # edit that deletes the `{"barkpark_json/6", :unread, "suspended_at", …}` row
  # from `@known_open` above, which is why both pins move in ONE commit: the
  # UNREAD arm refuses either half alone.
  #
  # MEASURED ON THIS TREE by the PIN CO-EDIT arm, which printed
  # "@go_tag_pinned 379 -> 380", never derived by arithmetic from the diff.
  #
  # CONTROL: the same scan with `internal/cloudclient/client.go` restored to its
  # origin/main content (`git show origin/main:internal/cloudclient/client.go`)
  # returns 379 — byte-equal to the value this line replaces, and green against
  # the old pin — so the scan is measuring the population these pins are taken
  # against and the +1 is this PR's tag and nothing else.
  #
  # `@go_tag_sites` below does NOT move, and that is MEASURED rather than
  # assumed: the SITE arm read 727 sites on this tree against 726 accounted for
  # by the OLD floor, and 380 names − 138 registered names + 485 registered
  # sites = 727 reconstructs it exactly. `suspended_at` is declared at exactly
  # ONE site, so it belongs to this pin's once-declared class and the register
  # refuses a row of 1 by name.
  #
  # `@emitted_pinned` does NOT move either — this slice writes no Elixir
  # serializer. It declares a READER for a key `barkpark_json/6` already emits,
  # which is the whole point of the pair.
  #
  # 380 -> 381 (cch-w69-bl-site-create-detail-is-cli-voiced-…). POST /v1/sites
  # stopped writing a CLI-voiced refusal `detail` and moved the terminal re-run
  # to its own key, `cli_hint`. THE GO TAG RIDES THAT SAME COMMIT AND IS NOT
  # OPTIONAL: `CloudRefusal.Detail` no longer carries the incantation, so without
  # `json:"cli_hint"` on `CloudRefusal.CLIHint` the key is LAUNDERED — the name
  # union would stay green while `json.Unmarshal` dropped it and `bp cloud site
  # create` printed a refusal with no fix in it (the #18607 shape). ONE new tag
  # SITE carrying ONE name the package did not have, so this pin moves by one and
  # the SITE register below does not move at all — the partition arm's expected
  # total follows this line alone (728 sites = 381 names + the register's 347
  # duplicated sites). MEASURED by the PIN CO-EDIT arm on this tree
  # ("@go_tag_pinned 380 -> 381"), never by arithmetic; `@emitted_pinned` HOLDS
  # at 176 and the co-edit arm printed only this one moved pin, which is the
  # measurement that the router's 422 bodies are outside the emit scanner's
  # corpus.
  # cli/sites-logs-box-error (task-3468f99ad5a4e9b8), MEASURED 2026-09-18 on this
  # branch rebased onto origin/main: 381 -> 383. box_error.go is a new source in
  # the corpus, and `boxErrorEnvelope` carries `hint` and `request_id` — of the
  # envelope's four keys, `code` and `message` were already in the package union
  # and ride free, so exactly TWO new NAMES land. MEASURED by the PIN CO-EDIT arm
  # ("@go_tag_pinned 381 -> 383"), never by arithmetic from the diff.
  #
  # cli-r21j-boxerror (task-bb5b44bcc5e233af), MEASURED 2026-09-20 by the
  # 999-technique on this branch rebased onto origin/main — the pin set to 999
  # and the per-pin refusal printed "385 json tag(s) found in
  # internal/cloudclient, the PIN is EXACTLY 999", never 383 + 2. 383 -> 385:
  # `BoxErrorEnvelope.fields/1` has emitted `box_error_message` and
  # `box_error_request_id` as SIBLING top-level keys since #19341 while no Go
  # decoder declared either, so json.Unmarshal dropped both in silence. Both are
  # names the package did not have — TWO new NAMES — and each lands at TWO sites
  # (SiteBuildLogRecord in site_build_log.go and SiteBuildLogBytes in
  # site_build_log_bytes.go), so they move this NAME floor AND enter the SITE
  # register below at 2 apiece.
  #
  # dr-w11-payload-divergence-close, MEASURED 2026-09-25 by the PIN CO-EDIT arm
  # on this branch off origin/main c423813d7 ("@go_tag_pinned 385 -> 395"),
  # never by arithmetic. TEN new NAMES, one site each, every one a KNOWN OPEN
  # :unread row this commit deletes: `Barkpark` gains region, server_type,
  # unreachable_count, unreachable_notification_sent, autoupdate_triggered_at
  # and custom_host; `Pressure` gains req_per_s and p95_ms; `SiteDeployment`
  # gains preview_host and preview_url. The same commit DELETES
  # `SiteDeployment.RuntimeTarget` (the :phantom row), which does NOT move this
  # NAME pin — runtime_target is still declared on three other structs — and
  # moves the SITE register's runtime_target row 4 -> 3 instead.
  # 395 -> 398 (dr-w15-s5, the site-deploy capability): THREE new NAMES —
  # `site_deploy` on `Barkpark`, and `configured` and `runner_alive` on the new
  # `SiteDeployCapability`. Its third tag, `reported_at`, is NOT a new name (it
  # rides free on the union beside `Pressure.ReportedAt`), so it moves the SITE
  # register's reported_at row 2 -> 3 instead of this pin — the exact class the
  # register exists for. MEASURED by the PIN CO-EDIT arm on this branch off
  # origin/main 70e354593 ("@go_tag_pinned 395 -> 398"), never by arithmetic.
  # 398 -> 399 (jpf-bl-siteplane-verify-probe): ONE new NAME, `skipped` on
  # `VerifyProbe` — verify.siteplane's conditional-probe flag (omitempty). One
  # site, a name the package did not have, so the SITE register does not move.
  # `VerifyProbe` is in no `@pairs` entry, so no paired decoder/emit arm reads
  # it. MEASURED by the PIN CO-EDIT arm on this branch off origin/main
  # bd0fdf27b ("@go_tag_pinned 398 -> 399"), never by arithmetic.
  # 399 -> 401 (task-4187bcf6d0424cfc): `DeploymentCancelResult`, the operator
  # cancel envelope, brings TWO new NAMES, `slot_free` and `next`. Its other
  # six sites ride existing names and move the SITE register instead
  # (deployment, failure_reason, id, ok, status x2). It is in no `@pairs` entry.
  # MEASURED by the PIN CO-EDIT arm on this branch off origin/main 850004359
  # ("@go_tag_pinned 399 -> 401"), never by arithmetic.
  # 401 -> 405 (task-5283ad9f9238f7fe): internal/cloudclient/adopt.go, the
  # POST /v1/barkparks/adopt envelope, brings FOUR new NAMES (`adopted`,
  # `armed`, `credential_id`, `credential_label`). Its other sites ride
  # existing names and move the SITE register instead. MEASURED by the PIN
  # CO-EDIT arm on this branch off origin/main bd3a30233
  # ("@go_tag_pinned 401 -> 405"), never by arithmetic.
  # 405 -> 407 (task-92b443a2c78a914f, a failed self-update's phase + tail): internal/cloudclient/client.go gains
  # `Barkpark.UpdateLastFailure` and the `UpdateFailure` struct: TWO new NAMES
  # (`update_last_failure`, and one of the struct's six tags not declared
  # anywhere before); its other tags ride existing names and move the SITE
  # register instead. MEASURED by the PIN CO-EDIT arm ("405 -> 407").
  # 407 -> 416 (task-9d72b5f86487cf9b, automatic service restarts):
  # internal/cloudclient/client.go gains `Pressure.ServiceRestarts`,
  # `ServiceRestartsCount`, `ServiceRestartsWindowS` and the `ServiceRestart`
  # row: NINE new NAMES (`service_restarts`, `service_restarts_count`,
  # `service_restarts_window_s`, `restarted_at`, `exit_kind`, `exit_status`,
  # `exit_signal`, `oom_killed`, `restart_counter`). `unit` and `result` ride
  # existing names and move the SITE register instead. MEASURED by the PIN
  # CO-EDIT arm ("407 -> 416").
  # 416 -> 417 (task-74c3c0ab88eb4f53, Sign in with Barkpark Cloud for an
  # external Studio): the new internal/cloudclient/studio_callbacks.go decodes
  # `StudioCallbacks.Callbacks`: ONE new NAME (`studio_callbacks`). MEASURED by
  # the PIN CO-EDIT arm ("416 -> 417").
  # 417 -> 422 (task-1d2936aa15f96bc2, rotate the admin token Cloud holds):
  # the new internal/cloudclient/admin_token_rotate.go decodes
  # `AdminTokenRotation`: FIVE new NAMES (`rotated`, `old_token_id`,
  # `new_token_id`, `seats_not_carried`, `old_token_status`). `barkpark_id`,
  # `label` and `workspace` ride existing names and move the SITE register.
  # MEASURED by the PIN CO-EDIT arm.
  # 422 -> 430 (task-c6185553d0bd7869, restore a box token's seats): the new
  # internal/cloudclient/token_seat_restore.go decodes `TokenSeatRestore` and
  # its plan. Eight new NAMES ride with it; `barkpark_id`, `reason`,
  # `refused`, `role`, `token` and `workspace` ride existing names and move
  # the SITE register, and `restore` is newly duplicated. MEASURED by the PIN
  # CO-EDIT arm.
  # 430 -> 431 (task-7cafe3817d21eda6, decision 0011): `Barkpark` decodes ONE
  # new NAME, `latest_release_commit`. MEASURED by the PIN CO-EDIT arm.
  # 431 -> 437 (bp barkparks backfill-media-sha1): the new
  # internal/cloudclient/media_sha1_backfill.go decodes `MediaSha1Backfill`
  # and its reply. Six new NAMES ride with it. MEASURED by the PIN CO-EDIT arm.
  # 437 -> 442 (task-48a556bfbe221dcf, bp cloud warm-pool): the new
  # internal/cloudclient/warm_pool.go decodes `WarmPoolStatus`: FIVE new NAMES
  # (`ready`, `worker_target`, `worker_pool`, `worker_seen_at`,
  # `worker_seen_ago_s`). None rides an existing name, so the SITE register
  # does not move. MEASURED by the PIN CO-EDIT arm ("437 -> 442").
  # 442 -> 444 (task-9de1dbcf13951044, `bp cloud status` says warm or new
  # server): `Barkpark.ProvisionConsole` and its `ProvisionConsoleLine` decode
  # TWO new NAMES, `provision_console` and `line`. The entry's `at` is not
  # decoded, so the SITE register does not move. The :unread row for
  # `provision_console` left @reconciled in the same change. MEASURED by the
  # PIN CO-EDIT arm on the tree merged with #27647 ("999 -> 444").
  # 444 -> 445 (a rollout that stops by itself says why): `RolloutState` decodes
  # ONE new NAME, `halted_reason`, which the rollout routes emit. The SITE register
  # does not move. MEASURED by the PIN CO-EDIT arm ("444 -> 445").
  @go_tag_pinned 445

  # ---------------------------------------------------------------------------
  # THE SITE ARM (dr-w26-bl-go-tag-arm-is-36-percent-blind)
  #
  # `@go_tag_pinned` counts NAMES, so it is a census of VOCABULARY and not of
  # coverage: a name declared at twelve sites can lose eleven of them and the
  # count never moves. MUTATION-PROVED on this tree, not predicted — turning
  # `SiteDeleteResult.Status` (`internal/cloudclient/client.go`, `json:"status"`,
  # a name declared at TWELVE sites) into `json:"-"` stops the CLI decoding the
  # `status` key of the live `DELETE /v1/sites/:id` envelope that
  # `renderSiteDeleted` prints, and left this file at 23 tests / 0 failures with
  # `go test ./internal/cloudclient/...` green. Deleting a UNIQUE name reds three
  # arms at once, which is the whole shape of the hole: the guard could only lose
  # when the LAST site of a name died.
  #
  # THE REGISTER BELOW CLOSES IT, and the closure is a PARTITION, not a
  # sampling. Every tag site in internal/cloudclient falls in exactly one class:
  #
  #   * a site of a name declared ONCE (172 of them) — deleting it deletes the
  #     NAME, so `@go_tag_pinned`'s `==` already reds. Not registered here.
  #   * a site of a name declared MORE THAN ONCE (101 names, 348 sites) — this is
  #     the blind class, and each row pins the exact multiplicity, so losing ONE
  #     of twelve `status` sites reds BY NAME.
  #
  # 172 + 348 = 520, and the two classes are asserted to reconstruct exactly
  # that total from `@go_tag_pinned` and this register, so a register edited
  # without the floor (or the reverse) reds rather than drifting. No tag site in
  # the package can be deleted without a red — that is the claim, and the
  # partition test is what makes it checkable rather than aspirational.
  #
  # MERGE HAZARD, the same one the floors already carry: these are `==`. A PR
  # that declares a tag whose NAME already exists in internal/cloudclient does
  # NOT move `@go_tag_pinned` (it rides free on the union) but DOES move a row
  # here — `team` and `scope` rode free in W19 S1, `sha`/`count`/`limit` in
  # W26 S3. Re-measure by the 999-technique after the other PR lands; never sum.
  #
  # AND IT FIRED ON THE VERY NEXT MERGE, which is why the numbers above are the
  # SECOND set this arm has carried. #12769 (this arm) was measured against a
  # base without #12763, which merged one commit earlier and declares `git_ref`,
  # `artifact_url`, `image_tag` and `detail` on `SiteDeployment`. All four names
  # ALREADY existed package-wide — declared by `Deployment`, `SiteStage` and
  # `WebhookProxyError` — which is precisely the laundering #12763 exists to
  # end, so `@go_tag_pinned` correctly did NOT move (273, both before and after)
  # and both PRs were green on their own bases. The SITE total went 516 -> 520
  # and main went red on the second merge. Re-measured here, never summed:
  # `artifact_url` 1 -> 2, `git_ref` 1 -> 2, `image_tag` 1 -> 2 (three names
  # crossing OUT of the once-declared class and INTO this register, so the
  # register grows by three ROWS as well as by sites) and `detail` 7 -> 8.
  #
  # Read that as the arm working rather than as the arm being fragile: a
  # four-site change that `@go_tag_pinned` structurally cannot see is exactly the
  # population this register was built to measure, and the first real one it met
  # it caught. The cost is real too and is not hidden: a name-union floor can be
  # bumped by whichever PR lands first, and this register cannot — it must be
  # re-measured on the MERGED tree. Two co-scoped PRs that are each green apart
  # will red main together, and the fix is always the same: measure, never sum.
  @go_tag_sites %{
    # ssw9-cli-prebuilt-followups, MEASURED 2026-09-16 on this branch rebased onto
    # origin/main: NEWLY DUPLICATED, 1 -> 2. `ArtifactUpload.SHA256` in
    # internal/cloudclient/client.go joins the single existing
    # `SiteDeployment.SourceDigest` declaration. The upload route answers with the
    # digest the CONTROL PLANE computed over the bytes it received, and this branch
    # reads it back so the round trip is verifiable from the client instead of
    # trusted — until now json.Unmarshal dropped the key in silence. The NAME was
    # already in the package union, so `@go_tag_pinned` does NOT move (the PIN
    # CO-EDIT arm printed "0 of 4 scalar pin(s) no longer match this tree, and the
    # SITE register moved too"); only this register can notice either site dying.
    # ssw11-bl-no-pat-mint-verb-in-bp, RE-MEASURED 2026-09-16 by name on the
    # tree rebased onto origin/main: internal/cloudclient/tokens.go (the
    # /v1/tokens PAT surface). `PAT.Abilities` and
    # `MintPATRequest.Abilities` — a name the package did not have, declared at
    # TWO sites, so it enters this register at 2.
    "abilities" => 2,
    # task-5283ad9f9238f7fe (bp barkparks adopt), MEASURED 2026-10-03 by the SITE arm on
    # this branch off origin/main bd3a30233: internal/cloudclient/adopt.go (AdoptRequest /
    # AdoptResult / AdoptStep, the POST /v1/barkparks/adopt envelope).
    # NEWLY DUPLICATED, 1 -> 2: `AdoptRequest.AdminToken` (the box token the
    # caller sends; Credentials.AdminToken is the other site).
    "admin_token" => 2,
    # media_sha1_backfill.go: NEWLY DUPLICATED, 1 -> 2.
    "applied" => 2,
    # media_sha1_backfill.go: NEWLY DUPLICATED, 1 -> 2.
    "apply" => 2,
    "artifact_sha256" => 2,
    "artifact_url" => 2,
    "as_of" => 5,
    "at" => 2,
    # cli/sites-log-bytes (task-801c6c33769ca01d), MEASURED 2026-09-12 on this branch rebased onto origin/main: site_build_log_bytes.go: NEWLY DUPLICATED, 1 -> 2. `SiteBuildLogBytes.Available` joins the single existing declaration — whether the box still holds the bytes at all.
    "available" => 2,
    # task-5283ad9f9238f7fe (bp barkparks adopt), MEASURED 2026-10-03 by the SITE arm on
    # this branch off origin/main bd3a30233: internal/cloudclient/adopt.go (AdoptRequest /
    # AdoptResult / AdoptStep, the POST /v1/barkparks/adopt envelope).
    # NEWLY DUPLICATED, 1 -> 2: `AdoptResult.Barkpark`, the adopted row.
    "barkpark" => 2,
    # media_sha1_backfill.go: 6 -> 7.
    "barkpark_id" => 7,
    # 6 -> 7 (dr-w22-s5): `DeployBoxDoor.Basis`.
    "basis" => 7,
    "became_live_at" => 2,
    # cli/sites-log-bytes (task-801c6c33769ca01d), MEASURED 2026-09-12 on this branch rebased onto origin/main: site_build_log_bytes.go: NEWLY DUPLICATED, 1 -> 2. `SiteBuildLogBytesRefusal.BoxLogState` joins the single existing declaration — the box-side state the refusal reports verbatim.
    # cli/sites-logs-box-error (task-3468f99ad5a4e9b8), MEASURED 2026-09-18:
    # NEWLY DUPLICATED, 1 -> 2. `box_error` was declared once
    # (SiteBuildLogRecord, where it was typed `string` and hard-failed the whole
    # record on the envelope shape the box actually sends); SiteBuildLogBytes now
    # declares it too. The bytes route had NEVER declared the key, though
    # BuildLogBytes has merged it all along from the byte-for-byte identical
    # box_error/1 clause — json.Unmarshal dropped it in silence, which is the
    # quieter half of the same fault. This register is the only guard that can
    # notice either site dying.
    "box_error" => 2,
    # cli-r21j-boxerror (task-bb5b44bcc5e233af), MEASURED 2026-09-20 by the
    # 999-technique on this branch rebased onto origin/main — the SITE arm's
    # four-way diff printed "newly duplicated: box_error_message x2,
    # box_error_request_id x2", never derived by adding 4 to the old site total.
    # Both are NEW NAMES (so `@go_tag_pinned` moves 383 -> 385 for them), born
    # here at 2 because each is declared on BOTH log decoders: SiteBuildLogRecord
    # (site_build_log.go) and SiteBuildLogBytes (site_build_log_bytes.go). The
    # producer has emitted them beside `box_error` since #19341; the name floor
    # can see them appear but only this register can notice EITHER site dying.
    "box_error_message" => 2,
    "box_error_request_id" => 2,
    "box_log_state" => 2,
    # cli/sites-logs-box-error (task-3468f99ad5a4e9b8), MEASURED 2026-09-18:
    # NEWLY DUPLICATED, 1 -> 2, and born alongside `box_error` for the same
    # reason — SiteBuildLogBytes declared neither of the 502 arm's own two keys.
    "box_status" => 2,
    # cli/sites-logs (task-6fde506907675a07): internal/cloudclient/site_build_log.go: NEWLY DUPLICATED, 1 -> 2. `SiteBuildLogRecord.BuildID` joins
    # the single existing declaration — the recorder's key, echoed on EVERY
    # answer including the refusals. It rides free on the NAME union.
    # cli/sites-log-bytes (task-801c6c33769ca01d), MEASURED 2026-09-12 on this branch rebased onto origin/main: site_build_log_bytes.go, 2 -> 3. `SiteBuildLogBytes.BuildID` — the same recorder key, now echoed by the BYTES answer too.
    "build_id" => 3,
    "build_log_url" => 2,
    # MetricsSpaceSites.Bytes joined the two existing `bytes` declarations
    # with the deployed-sites directory total (host-space report, W6 S4).
    # dr-bl-w7: 3 -> 5. MetricsSpaceConsumerRoot.Bytes (a root's tree size) and
    # MetricsSpaceResidual.Bytes (the unaccounted figure, which keeps the -1
    # sentinel when the residual refuses). Both ride free on the NAME union.
    "bytes" => 5,
    # dr-w11-bl-cancelled-rows-count-as-waiting: NEWLY DUPLICATED, 1 -> 3.
    # `cancelled` was declared once (DeployCensusOutcomes.Cancelled). The
    # delivery census now reports rows the fleet cancelled (D614(c)) as their
    # own explicit cohort — the `unmetered` precedent, counted and never dropped — so
    # DeployDelivery.Cancelled and DeployDeliverySite.Cancelled are two new
    # declarations of an EXISTING name: they ride free on the NAME union
    # (`@go_tag_pinned` does not move) and this row is born at 3.
    "cancelled" => 3,
    "censored" => 3,
    # cli/site-doctor-verb (ssw8-site-doctor): NEWLY DUPLICATED, 1 -> 2.
    # `SiteDoctorReport.CheckedAt` joins the single existing declaration.
    "checked_at" => 2,
    # dr-w16-s3-followup-class-vocabulary-unreachable: NEWLY DUPLICATED, 1 -> 2.
    # `classes` was declared once (DeployCensus.Classes — the classes THIS
    # WINDOW observed). `DeployVocabulary.Classes` is the ledger's whole class
    # ENUM, a different quantity under the same name, which is exactly the
    # collision this register exists to keep visible. It rides free on the NAME
    # union (`@go_tag_pinned` does not move for it) and this row is born at 2.
    "classes" => 2,
    "clock" => 3,
    # 2026-09-10 #17479: 3 -> 4, retry.go added. The throttle envelope's
    # `details.code` — an existing name at a new site.
    # cli/sites-logs-box-error (task-3468f99ad5a4e9b8), MEASURED 2026-09-18:
    # 4 -> 5. `boxErrorEnvelope.Code` in box_error.go — the box's OWN error code,
    # a fifth declaration of a name the package already had, so it rides free on
    # the NAME union and only this row moves.
    "code" => 5,
    "content_rev" => 2,
    # MetricsSpaceSites.Count joined the five existing `count` declarations
    # — the deployed-sites walk (host-space report, W6 S4). ssw8 (PR #14610)
    # added the seventh: ContentBinding.Count, the create-time document total
    # the control plane read through the new site's own token. It is a POINTER
    # in Go on purpose — the producer OMITS the key when the box published no
    # total, so absent and zero are different answers — but a `*int` field
    # carries the same ONE tag site an `int` would.
    # dr-bl-w7: 7 -> 8. MetricsSpaceConsumerRoot.Count — how many children the
    # walk FOUND, so a capped `top` list can say it is capped.
    # 8 -> 9 (dr-w22-s5): `DeployBoxDoorStatus.Count`.
    "count" => 9,
    # Pressure's HOST cpu busy-percent and RunawayProc's PER-PROCESS lifetime
    # average share one name and are different measurements — exactly the
    # collision this register exists to keep visible.
    "cpu_percent" => 2,
    # CROSSED INTO this register with the deferral-wait bound: `covering_bound`
    # was declared ONCE (DeployCoverageCohorts) and is now declared twice —
    # DeployDeferralWait carries the SAME token because both nodes are folded
    # from the same left-bounded covering query. A new DECLARATION of an
    # existing name, so it rides free on `@go_tag_pinned` (which counts names)
    # and is registered here at its exact multiplicity instead.
    "covering_bound" => 2,
    "covered" => 2,
    "current_deployment_id" => 2,
    # media_sha1_backfill.go: 2 -> 4.
    "dataset" => 4,
    # Crossed INTO this register in W6 S4 (declared ONCE before the host-space
    # report landed, twice now): MetricsSpace.DBSize joined the existing
    # `db_size` declaration. Same crossing for `reported_at`, `top_relations`
    # and `total_bytes` below — four names leaving the once-declared class, so
    # this register grows by four ROWS as well as by eight sites.
    "db_size" => 2,
    "deferred" => 3,
    "delivered" => 2,
    "deployment" => 4,
    # cli/sites-logs (task-6fde506907675a07): internal/cloudclient/site_build_log.go: NEWLY DUPLICATED, 1 -> 2. `SiteBuildLogRecord.DeploymentID`
    # joins the single existing declaration — the build-log route is
    # DEPLOYMENT-KEYED, so it echoes the id on every answer.
    # cli/sites-log-bytes (task-801c6c33769ca01d), MEASURED 2026-09-12 on this branch rebased onto origin/main: site_build_log_bytes.go, 2 -> 3. `SiteBuildLogBytes.DeploymentID` — the deployment the bytes belong to.
    "deployment_id" => 3,
    "deployments" => 2,
    # ssw8 (PR #14610): ContentBinding.Detail is the ninth — WHY an `unverified`
    # create-time binding read could not be confirmed. The name already existed
    # package-wide, so `@go_tag_pinned` structurally cannot see this site.
    # cli/sites-logs (task-6fde506907675a07): internal/cloudclient/site_build_log.go: 9 -> 10. `SiteBuildLogRecord.Detail` — the plane's human
    # sentence on a 409/410/502 build-log refusal.
    # cli/sites-log-bytes (task-801c6c33769ca01d), MEASURED 2026-09-12 on this branch rebased onto origin/main: site_build_log_bytes.go, 11 -> 12. `SiteBuildLogBytesRefusal.Detail`.
    # task-5283ad9f9238f7fe: 12 -> 13, `AdoptStep.Detail` (internal/cloudclient/adopt.go).
    "detail" => 13,
    # 2026-09-10 #17479: ADD => 2, retry.go added. NEWLY DUPLICATED, 1 -> 2: the
    # retry envelope's `details` object joins the single declaration in client.go.
    "details" => 2,
    # ssw8 (PR #14610): ContentBinding.DocType is the third — the type the
    # control plane actually READ at create, as against the type the site ROW
    # stores. Same name, different measurement: exactly the collision this
    # register exists to keep visible.
    "doc_type" => 3,
    "domains" => 3,
    "email" => 3,
    "environment" => 4,
    # isu-backlog-cloud-update-trigger-verb: +1 in selfupdate.go — the refusal envelope `decodeSelfUpdatePin/1` reads.
    # cli/sites-logs (task-6fde506907675a07): internal/cloudclient/site_build_log.go: 9 -> 10. `SiteBuildLogRecord.Error` — the build-log
    # refusal slug (not_found / box_unbound / build_log_evicted / box_unreachable).
    # 2026-09-10 #17479: 10 -> 11, retry.go added. The 429 envelope's `error`.
    # cli/sites-log-bytes (task-801c6c33769ca01d), MEASURED 2026-09-12 on this branch rebased onto origin/main: site_build_log_bytes.go, 11 -> 12. `SiteBuildLogBytesRefusal.Error`.
    "error" => 12,
    # cli/sites-log-bytes (task-801c6c33769ca01d), MEASURED 2026-09-12 on this branch rebased onto origin/main: site_build_log_bytes.go: NEWLY DUPLICATED, 1 -> 2. `SiteBuildLogBytes.EvictedAt` joins the single existing declaration — when the recorder dropped the log.
    "evicted_at" => 2,
    "evidence" => 2,
    # task-92b443a2c78a914f, MEASURED 2026-10-04 by the SITE arm: the new
    # `UpdateFailure` struct (internal/cloudclient/client.go) joins the one
    # existing declaration — NEWLY DUPLICATED, 1 -> 2. (Its `finished_at`,
    # `mode` and `source` tags moved those rows by one site each.)
    "exit_code" => 2,
    # ssw11-bl-no-pat-mint-verb-in-bp, RE-MEASURED 2026-09-16 by name on the
    # tree rebased onto origin/main: internal/cloudclient/tokens.go (the
    # /v1/tokens PAT surface). `PAT.ExpiresAt` joins the one
    # existing declaration elsewhere in the package — NEWLY DUPLICATED, 1 -> 2.
    "expires_at" => 2,
    # media_sha1_backfill.go: 2 -> 3.
    "failed" => 3,
    # deploy/sites-embed-failure-cause: `SiteDeploymentEmbed` (internal/cloudclient) is a THIRD declaration — the fleet list embed learned to name the cause.
    "failure_class" => 3,
    "failure_rate" => 2,
    # deploy/sites-embed-failure-cause: same third declaration on `SiteDeploymentEmbed` — the humanized reason rides beside the class.
    # cli/sites-logs (task-6fde506907675a07): internal/cloudclient/site_build_log.go: 3 -> 4. `SiteBuildLogRecord.FailureReason` — the recorder's
    # own honest reason, capped at 4000 bytes by the serializer.
    "failure_reason" => 5,
    # cli/sites-logs (task-6fde506907675a07): internal/cloudclient/site_build_log.go: NEWLY DUPLICATED, 1 -> 2. `SiteBuildLogRecord.FinishedAt`
    # joins the single existing declaration.
    "finished_at" => 3,
    "framework" => 5,
    "from" => 2,
    "git_ref" => 2,
    "headroom" => 2,
    # task-5283ad9f9238f7fe: 6 -> 7, `AdoptRequest.Host` (internal/cloudclient/adopt.go).
    "host" => 7,
    # cli/sites-logs-box-error (task-3468f99ad5a4e9b8), MEASURED 2026-09-18:
    # NEWLY DUPLICATED, 1 -> 2. `boxErrorEnvelope.Hint` joins the single existing
    # declaration — the box's own "retry shortly" advice, relayed rather than
    # reworded.
    "hint" => 2,
    # ssw11-bl-no-pat-mint-verb-in-bp, RE-MEASURED 2026-09-16 by name on the
    # tree rebased onto origin/main: internal/cloudclient/tokens.go (the
    # /v1/tokens PAT surface). `PAT.ID`, 14 -> 15.
    # media_sha1_backfill.go: 16 -> 17.
    "id" => 17,
    "image_tag" => 2,
    "in_flight" => 2,
    # ssw11-bl-no-pat-mint-verb-in-bp, RE-MEASURED 2026-09-16 by name on the
    # tree rebased onto origin/main: internal/cloudclient/tokens.go (the
    # /v1/tokens PAT surface). `PAT.InsertedAt`, 8 -> 9.
    "inserted_at" => 9,
    "instance" => 4,
    "instances" => 2,
    # cli/site-doctor-verb (ssw8-site-doctor): NEWLY DUPLICATED, 1 -> 2.
    # `SiteDoctorSubstrate.Key` joins the single existing declaration.
    "key" => 2,
    "kind" => 5,
    "label" => 7,
    "last_seen_at" => 2,
    # media_sha1_backfill.go: NEWLY DUPLICATED, 1 -> 2.
    "limit" => 2,
    "live" => 2,
    # dr-w16-bl-live-per-attempt-reaches-the-site-owner: NEWLY DUPLICATED, 1 -> 2.
    # `DeployCensusSite.LiveRate` joins `DeployCensus`'s fleet-level declaration.
    # It rides free on the NAME union (`@go_tag_pinned` does NOT move), which is
    # the whole reason the per-site field had to be declared on its own struct —
    # cloud's OFF-STRUCT arm reds on exactly this laundering, and did.
    "live_rate" => 2,
    # cli/sites-log-bytes (task-801c6c33769ca01d), MEASURED 2026-09-12 on this branch rebased onto origin/main: site_build_log_bytes.go: NEWLY DUPLICATED, 1 -> 2. `SiteBuildLogBytes.LogBytes` joins the single existing declaration — the recorded size, nil when never measured.
    "log_bytes" => 2,
    # cli/sites-log-bytes (task-801c6c33769ca01d), MEASURED 2026-09-12 on this branch rebased onto origin/main: site_build_log_bytes.go: NEWLY DUPLICATED, 1 -> 2. `SiteBuildLogBytes.LogPath` joins the single existing declaration.
    "log_path" => 2,
    # cli/sites-log-bytes (task-801c6c33769ca01d), MEASURED 2026-09-12 on this branch rebased onto origin/main: site_build_log_bytes.go: NEWLY DUPLICATED, 1 -> 2. `SiteBuildLogBytes.LogState` joins the single existing declaration.
    "log_state" => 2,
    "max" => 2,
    "measured_at" => 2,
    "meters" => 2,
    # dr-w24: Completeness.Method + Boundary.Method — two different derivation
    # labels sharing one name, kept visible here.
    "method" => 2,
    "min_sample" => 6,
    # cli/sites-logs (task-6fde506907675a07): internal/cloudclient/site_build_log.go: NEWLY DUPLICATED, 1 -> 2. `SiteBuildLogRecord.Mode` —
    # deploy/rollback/teardown, as the record captured it.
    "mode" => 3,
    # cli/sites-logs (task-6fde506907675a07): internal/cloudclient/site_build_log.go adds one name site (11 -> 12). `SiteBuildLogStage.Name` — one stage of the
    # recorded build ladder.
    # ssw11-bl-no-pat-mint-verb-in-bp, RE-MEASURED 2026-09-16 by name on the
    # tree rebased onto origin/main: internal/cloudclient/tokens.go (the
    # /v1/tokens PAT surface). `PAT.Name` and
    # `MintPATRequest.Name` — two new sites, 13 -> 15.
    # dr-w33-bl-delivery-sites-node-is-anonymous, MEASURED 2026-09-25 by the
    # SITE arm on this branch off origin/main c999ad5c7 ("name: 15 site(s) ->
    # 16"): `DeployDeliverySite.Name`, the same identity pair
    # `DeployCoverageSite` carries. `@go_tag_pinned` HOLDS at 395 — the name
    # already existed package-wide, so it rides free on the union.
    # task-5283ad9f9238f7fe: 16 -> 17, `AdoptRequest.Name` (internal/cloudclient/adopt.go).
    "name" => 17,
    "never_covered" => 3,
    "next_cursor" => 2,
    # isu-backlog-cloud-update-trigger-verb: +1 in selfupdate.go — `SelfUpdateResult.OK` — the 202 relay envelope's own flag.
    "ok" => 11,
    "oldest_pending_seconds" => 2,
    "p50" => 2,
    "p95" => 2,
    "pending" => 2,
    # isu-backlog-cloud-update-trigger-verb: +2 in selfupdate.go — TWO sites: `decodeSelfUpdatePin/1` reads the field at BOTH positions it is known to ride (inside the error object, then at the envelope top level), mirroring the console's updateConflict().
    "pinned_release" => 5,
    "population" => 2,
    "port" => 4,
    # cli/prebuilt-optin-read-path (ssw10-bl-prebuilt-enabled-no-read-path),
    # MEASURED 2026-09-12 on this branch rebased onto origin/main: NEWLY
    # DUPLICATED, 1 -> 2. `SpawnSite.PrebuiltEnabled` in
    # internal/cloudclient/client.go joins the single existing `Site.PrebuiltEnabled`
    # declaration — the read path this PR exists to add, so the flag the control
    # plane has serialized on every site-shaped route since W9 stops being
    # dropped by json.Unmarshal. The NAME was already in the package union, so
    # `@go_tag_pinned` does NOT move (the PIN CO-EDIT arm printed "0 of 4 scalar
    # pin(s) no longer match this tree, and the SITE register moved too") and
    # this row is the only pin that does. The partition total follows it:
    # 690 -> 691 accounted, which is what the tree measures.
    "prebuilt_enabled" => 2,
    "pressure" => 2,
    "project" => 2,
    "provider" => 3,
    "quantile" => 2,
    "reachable" => 3,
    # cli/sites-log-bytes (task-801c6c33769ca01d), MEASURED 2026-09-12 on this branch rebased onto origin/main: site_build_log_bytes.go: NEWLY DUPLICATED, 1 -> 2. `SiteBuildLogBytes.Record` joins the single existing declaration — which recorder row answered.
    "record" => 2,
    # dr-bl-w7: 9 -> 10. MetricsSpaceResidual.Reason — the machine-readable slug
    # a surface branches on to word a refusal ("roots-overlap-or-cross-a-mount"),
    # never prose parsed back into a decision.
    # cli/sites-logs (task-6fde506907675a07): internal/cloudclient/site_build_log.go adds one reason site (10 -> 11). `SiteBuildLogRecord.Reason` — the CLOSED relay
    # vocabulary `BuildLog.relay_reason/1` emits instead of an inspected term.
    # cli/sites-log-bytes (task-801c6c33769ca01d), MEASURED 2026-09-12 on this branch rebased onto origin/main: site_build_log_bytes.go, 11 -> 12. `SiteBuildLogBytesRefusal.Reason` — the closed refusal vocabulary the bytes reader names instead of inspecting a term.
    # media_sha1_backfill.go: 13 -> 14.
    "reason" => 14,
    "refused" => 5,
    # W6 S4: MetricsSpace.ReportedAt — the space report stamps its own cadence,
    # which is why it is not the health beat's `as_of`.
    # dr-w15-s5: SiteDeployCapability.ReportedAt, the beat the capability was
    # read off — 2 -> 3, riding free on the NAME union.
    "reported_at" => 3,
    "required" => 2,
    # task-9d72b5f86487cf9b: NEWLY DUPLICATED, 1 -> 2. `ServiceRestart.Result`
    # joins `SlotUnit.Result`, both systemd's own result word.
    "result" => 2,
    # 2026-09-10 #17479: ADD => 2, retry.go added. NEWLY DUPLICATED and the only
    # NEW NAME on this branch (the sole reason `@go_tag_pinned` moved at all):
    # `retry_after` is declared at BOTH levels of the throttle envelope — top and
    # inside `details` — so it is born at 2.
    "retry_after" => 2,
    # dr-bl-w7: `residual` crossed INTO this register. It was declared ONCE
    # (DeployCensus, the attempted-rows remainder) and is now declared on
    # MetricsSpace too — the space reading's own remainder, the bytes no
    # configured root accounts for. Two different remainders, one name:
    # `@go_tag_pinned` structurally CANNOT see the second site, so this row is
    # the only guard that can notice it being deleted.
    "residual" => 2,
    # task-c6185553d0bd7869: NEWLY DUPLICATED, 1 -> 2. `TokenSeatRestore.Plan`
    # (the envelope key) and `TokenSeatRestorePlan.Restore` (the seat rows).
    "restore" => 2,
    "role" => 5,
    # cli/sites-logs (task-6fde506907675a07): internal/cloudclient/site_build_log.go: 3 -> 4. `SiteBuildLogRecord.RuntimeTarget` — static/node,
    # as the record captured it.
    # dr-w11-payload-divergence-close: 4 -> 3. `SiteDeployment.RuntimeTarget`
    # DELETED — the :phantom allowlist row it carried is deleted in the same
    # commit. No deployment serializer ever emitted runtime_target (the plane
    # sends it only to the BOX, off site.kind), so the field decoded "" on every
    # real response. The three that remain: SpawnSite, the rollback result, and
    # SiteBuildLogRecord.
    "runtime_target" => 3,
    "sample" => 6,
    "scale_mode" => 2,
    "scope" => 4,
    "seconds" => 2,
    "series" => 2,
    "sha" => 2,
    "site" => 8,
    "site_id" => 5,
    # MetricsSpace.Sites joined the three existing `sites` declarations —
    # the deployed-sites section of the host-space report (W6 S4).
    # 4 -> 5 (dr-w10-s1): `BoxDeployRate.Sites` is a fifth declaration of a name
    # the package already had — it rides free on the NAME union, so
    # `@go_tag_pinned` does not move for it and this row does.
    "sites" => 5,
    # cli/sites-logs (task-6fde506907675a07): internal/cloudclient/site_build_log.go: 7 -> 8. `SiteBuildLogRecord.Slug` — the site slug the box
    # recorded the build under, echoed from the record.
    # cli/sites-log-bytes (task-801c6c33769ca01d), MEASURED 2026-09-12 on this branch rebased onto origin/main: site_build_log_bytes.go, 9 -> 10. `SiteBuildLogBytes.Slug`.
    # dr-w33-bl-delivery-sites-node-is-anonymous, MEASURED by the SITE arm on the
    # same tree ("slug: 10 site(s) -> 11"): `DeployDeliverySite.Slug`.
    # task-5283ad9f9238f7fe: 11 -> 12, `AdoptRequest.Slug` (internal/cloudclient/adopt.go).
    "slug" => 12,
    "source" => 4,
    "stage" => 3,
    # cli/sites-logs (task-6fde506907675a07): internal/cloudclient/site_build_log.go: 2 -> 3. `SiteBuildLogRecord.Stages` — the recorded stage
    # ladder, capped at 32 entries by the serializer.
    "stages" => 3,
    # cli/sites-logs (task-6fde506907675a07): internal/cloudclient/site_build_log.go: NEWLY DUPLICATED, 1 -> 2. `SiteBuildLogRecord.StartedAt`
    # joins the single existing declaration. `@go_tag_pinned` cannot see it.
    "started_at" => 2,
    # ssw8 (PR #14610): ContentBinding.Status is the fourteenth — "bound" or
    # "unverified", the create-time verdict itself. Rides free on the NAME
    # union, so only this row can notice the site being deleted.
    # dr-bl-w7: 14 -> 16. MetricsSpaceConsumerRoot.Status (read/degraded/absent/
    # unmeasured — the field that stops an absent root rendering as 0 bytes) and
    # MetricsSpaceResidual.Status (computed/undefined/unmeasured). Both are the
    # field a reader BRANCHES on, so only this row can notice a site dying.
    "state" => 3,
    # isu-backlog-cloud-update-trigger-verb: +1 in selfupdate.go — `SelfUpdateResult.Status` — the run state the CLI verdict QUOTES rather than inventing.
    # cli/sites-logs (task-6fde506907675a07): internal/cloudclient/site_build_log.go adds one status site (17 -> 18). `SiteBuildLogStage.Status` — one stage's verdict.
    # 18 -> 19 (dr-w22-s5): `DeployBoxDoorStatus.Status`.
    # ssw9-cli-prebuilt-followups, MEASURED 2026-09-16 on this branch rebased onto
    # origin/main: 19 -> 20. `ArtifactUpload.Status` — "already_uploaded" on the
    # control plane's 200 retry arm and ABSENT on the fresh 201, which is the field
    # the prebuilt receipt BRANCHES on: on the retry arm no driver was started by
    # this request, so claiming the bytes are about to be staged would date the
    # deploy to a request that did not cause it. Rides free on the NAME union.
    # task-5283ad9f9238f7fe: 22 -> 23, `AdoptStep.Status` (internal/cloudclient/adopt.go).
    "status" => 23,
    "team" => 4,
    "team_id" => 6,
    "template" => 2,
    # dr-w12-s8: `terminal_failure_rate` crossed INTO this register. It was
    # declared ONCE (DeployCensus, where it has been decoded and unemitted since
    # dr-w8-s1) and is now declared on DeployCensusSite too, because the per-site
    # rows emit it. `@go_tag_pinned` structurally CANNOT see that second site —
    # the name was already in the union — so this row is the only guard that can
    # notice it being deleted.
    # task-92b443a2c78a914f: `UpdateFailure.Tail` — NEWLY DUPLICATED, 1 -> 2.
    "tail" => 2,
    "terminal_failure_rate" => 2,
    "theme" => 2,
    "to" => 2,
    # ssw11-bl-no-pat-mint-verb-in-bp, RE-MEASURED 2026-09-16 by name on the
    # tree rebased onto origin/main: internal/cloudclient/tokens.go (the
    # /v1/tokens PAT surface). the mint envelope's own `token`
    # field (the plaintext, handed over once), 2 -> 3.
    "token" => 4,
    # dr-bl-w7: `top` crossed INTO this register. It was declared ONCE
    # (MetricsSpaceSites.Top, the biggest site slugs) and is now declared on
    # MetricsSpaceConsumerRoot too, naming a root's biggest children — the thing
    # an operator actually acts on (io.containerd.snapshotter.v1.overlayfs, not
    # /var/lib/containerd). The name was already in the union, so this row is
    # the only guard over that second site.
    "top" => 2,
    # W6 S4: MetricsSpace.TopRelations joined MetricsLatest.TopRelations.
    "top_relations" => 2,
    # W6 S4: MetricsSpaceRoot.TotalBytes joined MetricsSwap.TotalBytes.
    "total_bytes" => 2,
    "trigger" => 3,
    # cli/sites-log-bytes (task-801c6c33769ca01d), MEASURED 2026-09-12 on this branch rebased onto origin/main: site_build_log_bytes.go: NEWLY DUPLICATED, 1 -> 2. `SiteBuildLogBytes.Truncated` joins the single existing declaration — whether the tail is a prefix of the log.
    "truncated" => 2,
    # media_sha1_backfill.go: NEWLY DUPLICATED, 1 -> 2.
    "unhashed" => 2,
    # task-9d72b5f86487cf9b: 2 -> 3. `ServiceRestart.Unit`, the systemd unit
    # the restart happened to.
    "unit" => 3,
    "unmetered" => 2,
    "unreadable" => 3,
    "unresolved" => 2,
    "updated_at" => 5,
    # task-5283ad9f9238f7fe: 5 -> 6, `AdoptRequest.URL` (internal/cloudclient/adopt.go).
    "url" => 6,
    "usage" => 2,
    "value" => 5,
    "volume" => 2,
    # 2 -> 3 (dr-w10-s1): `BoxDeployRate.Window` — the pinned window travels WITH
    # the number it denominates, so it is declared a third time.
    "window" => 3,
    # task-5283ad9f9238f7fe: 2 -> 3, `AdoptResult.Adopted.Workspace` (internal/cloudclient/adopt.go).
    # task-c6185553d0bd7869: 4 -> 6, the restored seat row and the refused row
    # in internal/cloudclient/token_seat_restore.go.
    # media_sha1_backfill.go: 6 -> 8.
    "workspace" => 8
  }

  # The SITE arm's corpus, pinned. `Go.source/1` globs `*.go` and drops
  # `_test.go`, so its reach is whatever the directory happens to contain — and
  # the multiplicities above are exact only for THIS file set. A new non-test
  # source silently widens every count; pinning the list makes that a red with a
  # name on it instead of a floor that quietly means something else. (This also
  # corrects a fact in circulation: `client.go` has NOT been the whole corpus
  # since `deliveries.go` landed in W26 S3.)
  # isu-backlog-cloud-update-trigger-verb: `selfupdate.go` is the THIRD non-test
  # source — the client half of `bp cloud update <instance>`, the self-update
  # TRIGGER the console has printed as a copy-pasteable chip with no backing verb.
  # It moves this list and FOUR rows of the register below, and moves
  # `@go_tag_pinned` NOT AT ALL: every tag it declares (`ok`, `status`, `error`,
  # `pinned_release`) is already a NAME somewhere in the package, so all five new
  # declarations ride free on the name union and land entirely in the SITE arm —
  # which is the exact class of change `@go_tag_pinned` structurally cannot see,
  # and the reason this register exists.
  # cli/sites-logs (task-6fde506907675a07): internal/cloudclient/site_build_log.go is the FOURTH non-test source — the client half of the
  # operator build-log read path (GET /v1/sites/:id/deployments/:dep_id/build-log,
  # dr-bl-recorder-http-read-path). It declares 26 json tags across two structs,
  # 12 of them NEW NAMES (so `@go_tag_pinned` moves 340 -> 352) and 14 of them
  # names the package already had — 9 that bump an existing register row and 5
  # that were declared exactly once and are now duplicated. That split is the
  # register's whole reason to exist: the 14 ride free on the NAME union and
  # `@go_tag_pinned` structurally cannot see any of them.
  # 2026-09-10 #17479: retry.go added — the SIXTH non-test source, the client-side
  # 429/Retry-After backoff. All three registers were re-measured against
  # origin/main on the rebased tree (after #17490), not derived from the diff.
  # cli/sites-log-bytes (task-801c6c33769ca01d), MEASURED 2026-09-12 on this branch rebased onto origin/main: site_build_log_bytes.go added — the SEVENTH non-test source, the client
  # half of the recorded build-BYTES read path (SiteBuildLogBytes /
  # SiteBuildLogBytesRefusal). It declares 20 json tags: 3 NEW NAMES
  # (`log_scrub`, `tail`, `tail_bytes`) which move `@go_tag_pinned` 369 -> 372,
  # 6 that bump an existing register row, and 8 that were declared exactly once
  # and are now duplicated. The 14 ride free on the NAME union — the class
  # `@go_tag_pinned` structurally cannot see, which is why the register moves.
  # task-48a556bfbe221dcf: warm_pool.go added, the client half of
  # `bp cloud warm-pool`. Its five tags are all new NAMES, so only
  # `@go_tag_pinned` moves.
  # task-9de1dbcf13951044: provision_console.go added (ProvisionConsoleLine, one
  # `line` tag). Same: only `@go_tag_pinned` moves.
  @cloudclient_sources ~w(admin_token_rotate.go adopt.go box_error.go client.go deliveries.go media_sha1_backfill.go provision_console.go registry_detach.go retry.go selfupdate.go site_build_log.go site_build_log_bytes.go site_doctor.go studio_callbacks.go token_seat_restore.go tokens.go warm_pool.go)
  # ---------------------------------------------------------------------------

  # The barkpark_json family specifically, because it is where blind spot (1) was
  # measured. THE PROSE HERE USED TO RESTATE THE PAIR AS "59 keys with the :when
  # unwrap, 45 without" and both had since moved to 62 and 46 — a sentence
  # describing two attributes that sat four lines below it, wrong, with nothing
  # able to notice. It states the INVARIANT instead now, which is what the pair
  # is for and what does not go stale: the `:when` unwrap is worth exactly the
  # 14 vitals, and the two counts must move INDEPENDENTLY — `blind` tracking
  # `seeing` would destroy the blind-spot measurement silently and in the green
  # direction. The numbers live below, once each, and the PIN CO-EDIT arm reads
  # them from there.
  # 62 -> 63: the `runaway_procs` key merge_pressure/2 now emits (see
  # @emitted_pinned above) is inside the barkpark_json family.
  # 64 -> 65 and 47 -> 48 (cch-w54-bl): `suspended_at` lands in the base map
  # literal of `barkpark_json/6`, which BOTH walkers reach — the blind walker's
  # miss is the guarded merge_* clauses, not the base map — so this is the case
  # where the two counts legitimately move together. That is not the pair
  # tracking each other: the INVARIANT below (`seeing - blind == 14`, the
  # vitals behind the `:when` unwrap) is unchanged by this key, and it is the
  # invariant, not the equality of the deltas, that the arm checks.
  # 65 -> 67 (dr-bl-w5-failed-slot-unit-is-invisible), and `blind` does NOT move:
  # `slot_units` and `slot_units_truncated` land in `merge_pressure/2`, whose
  # clause is `when is_map(payload)` — exactly the guarded clause the blind
  # walker drops. So this is the OPPOSITE case to `suspended_at` above and the
  # one the pair exists to distinguish: the two counts move INDEPENDENTLY, which
  # is the whole reason they are two attributes. `blind` tracking `seeing` here
  # would have destroyed the blind-spot measurement silently and in the green
  # direction — the pressure block is exactly what the blind walker cannot see.
  #
  # 67 -> 68 and 48 -> 49 (dr-w22-bl): `git_commit_first_seen_at` lands in the
  # BASE MAP LITERAL of `barkpark_json/6`, which BOTH walkers reach — so unlike
  # `slot_units` directly above, this key moves the pair TOGETHER. The two cases
  # now sit adjacent in this file, which is the clearest statement of what the
  # pair measures: the gap between them is the guarded `merge_*` clauses and
  # nothing else, and the arm's invariant (`seeing - blind == 14`) is unmoved by
  # either key. `suspended_at` was the same shape as this one.
  # 68/49 -> 69/50 (dr-w10-s1): `deploy_rate` is emitted by the guarded
  # `merge_deploy_rate/2` clause AND is a plain map key, so BOTH walkers see it
  # and the pair moves together — the invariant `seeing - blind == 14` is
  # unmoved, which is exactly what a key of this shape must do.
  # 69/50 -> 70/51 (dr-w15-s5): `site_deploy` is the same shape as
  # `deploy_rate` — the guarded `merge_capability/2` clause emits it AND its
  # unguarded twin puts `@unmeasured_site_deploy` under the same key — so BOTH
  # walkers see it and the pair moves TOGETHER; `seeing - blind == 14` is
  # unmoved. The node's interior lives in its own pair and is not in this
  # family. MEASURED by the PIN CO-EDIT arm ("69 -> 70", "50 -> 51").
  # 70/51 -> 71/52 (task-92b443a2c78a914f, a failed self-update's phase + tail): `update_last_failure` is a plain
  # key in the base literal, so BOTH walkers see it and the pair moves
  # together; `seeing - blind == 14` is unmoved. MEASURED by the PIN CO-EDIT
  # arm ("70 -> 71", "51 -> 52").
  # 71 -> 74 (task-9d72b5f86487cf9b): the three service_restarts keys land in
  # `merge_pressure/2`'s guarded clause, which only the :when-unwrapping
  # walker sees, so `blind` stays put. MEASURED by the PIN CO-EDIT arm.
  # 74/52 -> 75/53 (task-7cafe3817d21eda6, decision 0011):
  # `latest_release_commit` is a plain key in the base literal, so BOTH walkers
  # see it and the pair moves together. MEASURED by the PIN CO-EDIT arm.
  @barkpark_family_keys 75
  @barkpark_family_keys_blind 53

  # ---------------------------------------------------------------------------

  # `route:` is the ROUTE-LEVEL arm (dr-w18-bl-route-added-keys-escape-the-census).
  # It is DECLARED PER PAIR, never auto-discovered, for the same reason `schema:`
  # is (charter D426): pointed at the tree, a scanner over every macro-generated
  # route body is a different instrument with its own false-positive class, and
  # the wave-14 ruling below kept route envelopes out of this census on exactly
  # that ground. A declaration is narrower than a scanner and carries no
  # discovery risk — the pair NAMES the one route that composes its wire, and the
  # keys that route adds join the same UNREAD/PHANTOM arms every serializer key
  # already faces. Route additions are TOP-LEVEL by construction, so a `nested:`
  # pair never picks them up: the nested contract is the literal map inside the
  # serializer, and a route `Map.put` cannot reach into it.
  defp emitted(%{file: file, entry: entry} = pair, opts \\ []) do
    payloads =
      [{file, entry} | Map.get(pair, :also, [])]
      |> Enum.map(fn {f, e} -> Extract.payload(f, e, opts) end)

    route_payload =
      case Map.get(pair, :route) do
        nil -> nil
        {f, verb, route} -> Extract.route_payload(f, verb, route, opts)
      end

    keys =
      payloads
      |> Enum.map(fn p ->
        case Map.get(pair, :nested) do
          nil -> p.top
          key -> Map.get(p.nested, key, MapSet.new())
        end
      end)
      |> Enum.reduce(MapSet.new(), &MapSet.union/2)

    keys =
      case {route_payload, Map.get(pair, :nested)} do
        {nil, _} -> keys
        {_, key} when is_binary(key) -> keys
        {rp, nil} -> MapSet.union(keys, rp.top)
      end

    unresolvable =
      Enum.flat_map(payloads, & &1.unresolvable) ++
        if(route_payload, do: route_payload.unresolvable, else: [])

    %{keys: keys, unresolvable: unresolvable}
  end

  defp route_added(pair) do
    case Map.get(pair, :route) do
      nil -> MapSet.new()
      {f, verb, route} -> Extract.route_payload(f, verb, route).top
    end
  end

  defp total_emitted(opts) do
    Enum.reduce(@wire_pairs, 0, fn pair, acc -> acc + MapSet.size(emitted(pair, opts).keys) end)
  end

  defp allowed(payload, arm) do
    @allowlist
    |> Enum.filter(fn {p, a, _k, _r} -> p == payload and a == arm end)
    |> Enum.map(fn {_p, _a, k, _r} -> k end)
    |> MapSet.new()
  end

  # ---------------------------------------------------------------------------
  # Side A can SEE what it claims to census
  # ---------------------------------------------------------------------------

  test "the extractor sees the merge_* PIPELINE, not just the base map literal" do
    p = Extract.payload(@router, {:barkpark_json, 6})

    assert p.unresolvable == []

    # The base literal is 42 keys (jpf-w1-queue-age-alarm added
    # queued_deploy_age_seconds; cch-w54-bl added suspended_at; dr-w22-bl added
    # git_commit_first_seen_at) — what a regex would report. The pipeline adds
    # the four job-status keys, the two list keys, and `pressure`: 42 + 7 = 49,
    # and the SUM is the point. This arm
    # exists to prove the extractor walks the pipeline rather than the literal,
    # so it must stay a literal number that moves when either side does — the
    # seven pipeline keys are re-listed by name below precisely so a base-literal
    # growth like this one cannot be mistaken for the pipeline being seen.
    #
    # 49 -> 50 (dr-w10-s1): `deploy_rate` is the EIGHTH pipeline key —
    # `merge_deploy_rate/2`, the guarded twin of `merge_pressure/2`. It is
    # re-listed by name below for the same reason `pressure` is.
    #
    # 50 -> 51 (dr-w15-s5): `site_deploy` is the NINTH pipeline key —
    # `merge_capability/2`, reading the same beat `merge_pressure/2` reads.
    #
    # 51 -> 52 (task-92b443a2c78a914f, a failed self-update's phase + tail): `update_last_failure` joins the base
    # literal (not the pipeline), which this literal number counts too.
    #
    # 52 -> 53 (task-7cafe3817d21eda6, decision 0011): `latest_release_commit`
    # joins the base literal.
    assert MapSet.size(p.top) == 53

    for key <- ~w(provision_status provision_error deprovision_status deprovision_error
                  provision_steps provision_console pressure deploy_rate site_deploy) do
      assert key in p.top, "#{key} is added by the merge_* pipeline and was not collected"
    end
  end

  test "GUARDED-CLAUSE BLIND SPOT: unwrapping :when is worth 14 keys, and they are the vitals" do
    seeing = MapSet.size(emitted(barkpark()).keys) + MapSet.size(emitted(pressure()).keys)

    blind =
      MapSet.size(emitted(barkpark(), unwrap_when: false).keys) +
        MapSet.size(emitted(pressure(), unwrap_when: false).keys)

    assert seeing == @barkpark_family_keys
    assert blind == @barkpark_family_keys_blind

    # The loss is EXACTLY the pressure block: merge_pressure/2's measured clause
    # is `when is_map(payload)`, and its unguarded twin puts the attribute.
    assert "cpu_percent" in emitted(pressure()).keys
    refute "cpu_percent" in emitted(pressure(), unwrap_when: false).keys
  end

  test "ANTI-VACUITY FLOOR: a neutered walker REFUSES rather than reporting a clean tree" do
    assert total_emitted([]) == @emitted_pinned,
           "#{total_emitted([])} emitted key(s) collected, the PIN is EXACTLY #{@emitted_pinned} — " <>
             "FEWER means the EXTRACTOR is broken, not the payload shrunk: check " <>
             "Extract.clauses/4 (a new def syntax it does not match) before touching the pin. " <>
             "MORE means a serializer GREW, and if the UNREAD arm above is still green the new " <>
             "key's NAME was already in the file-global Go union (charter D260) — the key is " <>
             "LAUNDERED, not read. Find the struct that should decode it before raising this " <>
             "pin; the walker is fine."

    # And the floor can LOSE: run the identical assertion against a walker that
    # matches nothing, which is what a future unmatched syntax looks like.
    assert_raise ExUnit.AssertionError, fn ->
      broken = total_emitted(walker: :broken)

      assert broken == @emitted_pinned,
             "#{broken} emitted key(s) collected, the PIN is EXACTLY #{@emitted_pinned}"
    end

    assert total_emitted(walker: :broken) == 0
  end

  # THE PINS ARE REPORTED TOGETHER, IN ONE RUN. Before this arm the four `==`
  # pins arrived in ROUNDS: `@go_tag_pinned` moves the moment a Go field lands,
  # while `@emitted_pinned` and the `@barkpark_family_keys` pair only move once
  # the EMIT side is corrected — so a two-field change cost four passes of the
  # 999-technique, and the last two ambushed a builder who believed they were
  # done. This measures all four in ONE pass and names EVERY one that moved,
  # with the value to write, so the co-edit is one edit and not a treasure hunt.
  #
  # IT MEASURES; IT DOES NOT DERIVE. Every pin stays a committed literal. A
  # bound computed from the corpus it bounds can never red — which is why the
  # sibling census's line ANCHOR could be resolved from source and these four
  # cannot. This arm changes WHEN you learn, never WHETHER the gate can fail:
  # delete it and all four per-pin arms still red exactly as before.
  test "PIN CO-EDIT: every moved pin is named in ONE run, with the value to write" do
    src = Go.source(@cloudclient)

    seeing = MapSet.size(emitted(barkpark()).keys) + MapSet.size(emitted(pressure()).keys)

    blind =
      MapSet.size(emitted(barkpark(), unwrap_when: false).keys) +
        MapSet.size(emitted(pressure(), unwrap_when: false).keys)

    measured = [
      {"@go_tag_pinned", @go_tag_pinned, MapSet.size(Go.all_tags(src)),
       "json tag NAMES in internal/cloudclient"},
      {"@emitted_pinned", @emitted_pinned, total_emitted([]), "emitted key(s) collected"},
      {"@barkpark_family_keys", @barkpark_family_keys, seeing,
       "barkpark_json family keys the :when-unwrapping walker sees"},
      {"@barkpark_family_keys_blind", @barkpark_family_keys_blind, blind,
       "the same family through the walker that puts the attribute — INDEPENDENT of the line above"}
    ]

    # THE REGISTER IS A MAP, SO IT IS REPORTED AS MOVED-OR-NOT AND NEVER AS A
    # NUMBER. A multiplicity can change with `map_size` unmoved, and the SITE
    # arm below already prints the exact four-way diff (lost / gained / newly
    # duplicated / no longer duplicated) — this line exists so the co-edit list
    # is HONEST about including it, rather than promising "every moved pin" and
    # silently meaning "every moved SCALAR pin", which is the same over-promise
    # this whole arm was written to stop.
    register_moved? =
      Go.tag_sites(src) |> Enum.filter(fn {_n, c} -> c > 1 end) |> Map.new() != @go_tag_sites

    register_note =
      if register_moved?,
        do:
          "\n               @go_tag_sites                MOVED   (a map — see " <>
            "`SITE: every tag name declared more than once...` for the four-way diff)",
        else: ""

    moved = Enum.reject(measured, fn {_, pinned, actual, _} -> pinned == actual end)

    assert moved == [] and not register_moved?,
           """
           #{length(moved)} of #{length(measured)} scalar pin(s) no longer match this tree#{if register_moved?, do: ", and the SITE register moved too", else: ""}.

           #{Enum.map_join(moved, "\n", fn {name, pinned, actual, what} -> "               #{String.pad_trailing(name, 28)} #{pinned} -> #{actual}   (#{what})" end)}#{register_note}

           EVERY moved pin is listed above — that is this arm's whole job. The
           per-pin arms below red one at a time and in ROUNDS, because some of
           these only move after the emit side is corrected; you should not have
           to discover the second half after believing you were done.

           The right-hand column is MEASURED on this tree by the same expression
           the per-pin arm uses, so it is the 999-technique's answer without the
           999 round trip. Write those values, in the SAME commit as the change
           that moved them, and say in the comment WHY each moved.

           DO NOT convert these to `>=` to make this go away. The `==` catches
           FEWER (the scanner broke) and MORE (a key landed unannounced); `>=`
           was tried and let #10474 ship a tag of slack. And do not compute any
           of them from the corpus — a bound derived from what it bounds can
           never red.
           """
  end

  # ---------------------------------------------------------------------------
  # THE PINS ARE MODULE ATTRIBUTES, AND MODULE ATTRIBUTES ARE LAST-WINS
  # (found 2026-09-02 while rebasing #14940 onto the merged #14886)
  #
  # Every pin above is a committed literal held in a module attribute, and
  # `@go_tag_pinned 313` followed twelve lines later by `@go_tag_pinned 322`
  # COMPILES: Elixir keeps the LAST write, the census reads 322, and there is no
  # warning, no red, and nothing anywhere in this file that can tell you it sets
  # its own pin twice. That is not hypothetical. #14795 (space residual)
  # re-emitted the line as 313, #14886 (slot_units) re-emitted it as 322, a
  # rebase kept BOTH, and this census was GREEN over a file with two assignments
  # to the same pin. Every arm above measures the TREE; not one of them can see
  # the census's own source, so the one thing they all depend on was the one
  # thing nothing checked.
  #
  # This arm reads the file the census is written in and refuses when a pin is
  # assigned anything other than exactly once, naming the attribute and EVERY
  # line it is set on. Deliberately whole-FILE rather than per-module: a pin name
  # that turns up in two modules of this file is the same ambush wearing a
  # different hat, and every pin here is uniquely named today.
  #
  # THE LIST IS DISCOVERED, NOT DECLARED, so it cannot rot behind a new pin: an
  # `@name <integer>` line IS a pin by construction. The four the report named
  # are then asserted present, so a discovery that quietly finds nothing reds
  # instead of passing over an empty set.
  @required_pins ~w(go_tag_pinned emitted_pinned barkpark_family_keys barkpark_family_keys_blind)a

  test "SINGLE PIN: every pin is assigned EXACTLY ONCE in this file (last-wins is invisible)" do
    path = __ENV__.file

    assert File.exists?(path),
           "the census cannot read its own source at #{path}; this arm is vacuous without it"

    lines = path |> File.read!() |> String.split("\n")

    discovered =
      lines
      |> Enum.flat_map(fn line ->
        case Regex.run(~r/^\s*@([a-z_]+) -?\d+\s*$/, line) do
          [_, name] -> [String.to_atom(name)]
          nil -> []
        end
      end)
      |> Enum.uniq()

    for required <- @required_pins do
      assert required in discovered,
             "@#{required} is assigned to no integer literal anywhere in " <>
               "#{Path.relative_to_cwd(path)} — the pin was renamed or deleted, and this " <>
               "arm would have gone vacuous over it rather than red."
    end

    sites = Map.new(discovered, fn name -> {name, assignment_lines(lines, name)} end)

    doubled = Enum.reject(sites, fn {_name, at} -> length(at) == 1 end)

    assert doubled == [],
           """
           #{length(doubled)} of #{map_size(sites)} pin(s) are NOT assigned exactly once in
           #{Path.relative_to_cwd(path)}:

           #{Enum.map_join(doubled, "\n", fn {name, at} -> "               #{String.pad_trailing("@" <> Atom.to_string(name), 30)} assigned #{length(at)} time(s), at line(s) #{Enum.join(at, ", ")}" end)}

           Elixir module attributes are LAST-WINS. Two assignments COMPILE, the
           census silently reads the second, and every arm above stays green over
           a file that sets its own pin twice — which is how a rebase that kept
           both #14795's 313 and #14886's 322 shipped a green gate over a
           double-set go-tag pin.

           Delete the stale line; keep ONE. Do NOT sum the two values and do not
           assume the surviving one is right: re-measure on the MERGED tree with
           the 999-technique, or read the value the PIN CO-EDIT arm prints, and
           write that.
           """

    # AND IT CAN LOSE. The counter is run against a source that sets one pin
    # twice — the exact shape this arm exists for — so an edit that neuters the
    # pattern reds here instead of going quietly blind over the real file.
    assert assignment_lines(
             ["  @go_tag_pinned 313", "  x = 1", "  @go_tag_pinned 322"],
             :go_tag_pinned
           ) == [1, 3]

    # And a pin is not a PREFIX of its neighbour: the `_blind` line must not
    # count toward `@barkpark_family_keys`, or the two pins would red as one.
    assert assignment_lines(["  @barkpark_family_keys_blind 49"], :barkpark_family_keys) == []
  end

  # The line numbers (1-based) this file assigns `@name` on.
  defp assignment_lines(lines, name) do
    pattern = ~r/^\s*@#{name}\s/

    lines
    |> Enum.with_index(1)
    |> Enum.filter(fn {line, _no} -> Regex.match?(pattern, line) end)
    |> Enum.map(fn {_line, no} -> no end)
  end

  test "UNRESOLVABLE KEYS RED rather than drop — proven against merge_job_status/4 itself" do
    # WITHOUT the call site's bindings, both keys are parameters and cannot be
    # resolved. They must be REFUSED by name and line, never silently dropped —
    # dropping them is what makes four real keys look like Go phantoms.
    refusals = Extract.merger_writes(@router, {:merge_job_status, 4}, %{}).unresolvable

    assert length(refusals) >= 1
    joined = Enum.join(refusals, "\n")
    assert joined =~ "unresolvable key"
    assert joined =~ "status_key"
    assert joined =~ "router.ex:"

    # WITH them, the four real keys resolve and nothing is refused.
    bound =
      Extract.merger_writes(@router, {:merge_job_status, 4}, %{
        status_key: :provision_status,
        error_key: :provision_error
      })

    assert bound.unresolvable == []
    assert MapSet.new(["provision_status", "provision_error"]) == bound.top
  end

  test "no censused serializer carries an unresolvable key" do
    for pair <- @pairs do
      assert emitted(pair).unresolvable == [],
             "#{pair.name}: #{Enum.join(emitted(pair).unresolvable, "; ")}"
    end
  end

  # ---------------------------------------------------------------------------
  # THE ROUTE ARM CAN SEE — dr-w18-bl-route-added-keys-escape-the-census
  # ---------------------------------------------------------------------------
  # Every arm above is a DIVERGENCE arm: it reds when two sides disagree. None of
  # them reds when the route walker returns an empty set, because an empty set
  # disagrees with nothing — it is the shape a walker that silently stopped
  # matching produces, and it reads as a clean tree. That is the exact failure
  # the file's anti-vacuity floors exist for, and the route arm needs its own:
  # route macro shapes and route PATHS move, and `Extract.route_bodies/3` matches
  # a literal `get "<path>" do`.
  #
  # Two assertions, and they fail for different reasons on purpose. The FLOOR
  # says the declared route is genuinely read (a key set that went empty reds
  # here first, before any pin). The REFUSAL says the walker is honest about not
  # finding a route rather than answering an empty set — proven against a path
  # that does not exist, which is what a rotted declaration looks like.
  test "ROUTE ARM FLOOR: a declared route is genuinely walked, not silently empty" do
    for pair <- Enum.filter(@pairs, &Map.has_key?(&1, :route)) do
      {_f, verb, route} = pair.route
      keys = route_added(pair)

      refute Enum.empty?(keys),
             "#{pair.name}: `route: #{inspect(verb)} #{route}` collected ZERO keys. " <>
               "A route walker that stops matching reports no divergence and passes. " <>
               "Check Extract.route_bodies/3 (the route macro shape) and " <>
               "Extract.ok_payload_exprs/1 (the json(conn, 200, …) shape) before " <>
               "assuming the route stopped adding keys."

      assert MapSet.subset?(keys, emitted(pair).keys),
             "#{pair.name}: route-added #{inspect(MapSet.to_list(keys))} is not inside the " <>
               "pair's emitted set — emitted/1 stopped folding the route arm in, so every " <>
               "key this row exists to census is back to being invisible."
    end
  end

  test "ROUTE ARM REFUSES: a route it cannot find is an unresolvable, never an empty set" do
    missing =
      Extract.route_payload(@router, :get, "/v1/deploy-ledger/census-that-does-not-exist")

    assert missing.top == MapSet.new()

    assert Enum.any?(missing.unresolvable, &String.contains?(&1, "no get")),
           "a route path that does not resolve must REFUSE by name: #{inspect(missing.unresolvable)}"

    # The CONTROL: the same call against the path that DOES exist resolves with
    # no refusal at all, so the arm above is measuring the missing route and not
    # a walker that refuses everything.
    present = Extract.route_payload(@router, :get, "/v1/deploy-ledger/census")
    assert present.unresolvable == []
    assert "scope" in present.top
  end

  test "@unmetered_pressure and merge_pressure/2's measured arm are the SAME shape" do
    # The "never beaten" arm and the "beaten" arm must be key-identical, or a
    # consumer that destructures the block crashes on exactly the boxes that have
    # not reported — the population this payload exists to describe honestly.
    assert Extract.attribute_map_keys(@router, :unmetered_pressure) == emitted(pressure()).keys
  end

  test "@unmeasured_site_deploy and merge_capability/2's measured arm are the SAME shape" do
    # dr-w15-s5, the same reason as the pressure arm above: the never-beaten /
    # never-probed arm is the one most boxes take today, and a consumer that
    # destructures the block must not crash on exactly those boxes.
    assert Extract.attribute_map_keys(@router, :unmeasured_site_deploy) ==
             emitted(site_deploy()).keys

    assert MapSet.size(emitted(site_deploy()).keys) == 3
  end

  # ---------------------------------------------------------------------------
  # Side B can SEE what it claims to census
  # ---------------------------------------------------------------------------

  test "every paired Go decoder exists and carries tags" do
    src = Go.source(@cloudclient)

    for %{go: name} <- @wire_pairs do
      tags = Go.struct_tags(src, name)
      assert tags, "internal/cloudclient declares no `type #{name} struct` — the pair is dead"
      assert MapSet.size(tags) > 0, "#{name} carries no json tags"
    end

    assert MapSet.size(Go.all_tags(src)) == @go_tag_pinned,
           "#{MapSet.size(Go.all_tags(src))} json tag(s) found in internal/cloudclient, " <>
             "the PIN is EXACTLY #{@go_tag_pinned} — either the TAG SCANNER is broken (fewer) or " <>
             "a tag landed without the floor following it (more, which is how #10474 shipped " <>
             "one tag of slack under the old `>=`)."
  end

  # THE PER-STRUCT UNREAD ARM (dr-w23-s6) — the generalisation of charter D260.
  #
  # `Go.all_tags/1` is FILE-GLOBAL: it unions every json tag in
  # internal/cloudclient, so a key whose name collides with ANY unrelated
  # struct's tag passes the UNREAD arm without a single line being added to the
  # struct that actually decodes it. `json.Unmarshal` then drops the key on the
  # floor and nothing in this file can say so.
  #
  # This arm was TWO HARDCODED SPOT-GUARDS until dr-w23-s6 — one pinning
  # `census/3`'s cohort keys to `DeployCensus`, one pinning `site_row/2`'s `live`
  # to `DeployCensusSite`. Each was written the day its own bug was found, and
  # NEITHER covered the pair that was actually laundering. Measured across all
  # NINE pairs at the time this arm landed (the slice's own brief said seven —
  # two pairs were added between filing and build, which is why the arm reads
  # `@pairs` and never a typed count):
  #
  #   site_deployment_json/3 -> SiteDeployment: emitted=31 own=25 LAUNDERED=4
  #     artifact_url  (declared only by: Deployment)
  #     detail        (declared only by: SiteStage, WebhookProxyError)
  #     git_ref       (declared only by: Deployment)
  #     image_tag     (declared only by: Deployment)
  #   every other pair: LAUNDERED=0
  #
  # MECHANISM: `site_deployment_json/3` pipes the narrow producer
  # `deployment_json/1`, so the WIDE wire carries the NARROW payload's fields.
  # The narrow struct `Deployment` declares them, the wide `SiteDeployment` did
  # not, and the file-global union greened it. The human consequence was two
  # deploy readers on one platform, one silently poorer: `bp sites` printed
  # image/git_ref/artifact and `bp cloud site status` could not.
  #
  # `detail` is the sharpest of the four and the reason a NAME-based union can
  # never be trusted here: the top-level `detail` (the DEPLOYMENT's own caption,
  # router.ex `deployment_json/1`) and `SiteStage.Detail` (the PER-STAGE caption,
  # `Sites.Deploy.stages/1`) are different values that happen to share a name.
  # The union cannot tell them apart. This arm does not have to — it asks only
  # whether the struct that decodes THIS payload declares the key.
  #
  # SCOPE, stated rather than implied: this asks whether the key is DECLARED on
  # its own struct, not whether anything RENDERS it. That is the RENDER arm's
  # question, and it covers PlatformDelivery only today.
  test "OFF-STRUCT: every emitted key the package decodes is declared on ITS OWN paired struct" do
    src = Go.source(@cloudclient)
    all = Go.all_tags(src)

    # EVERY pair is measured before anything is asserted, and the report below
    # prints ALL of them — including the ones with nothing to report. A per-pair
    # `assert` inside the loop aborts at the first offender, which would leave a
    # reader unable to tell "the other pairs are clean" from "the other pairs
    # were never reached" — the same absence-vs-silence confusion this whole
    # census exists to refuse.
    rows =
      for pair <- @pairs do
        own = Go.struct_tags(src, pair.go)

        assert own,
               "#{pair.name}: internal/cloudclient declares no `type #{pair.go} struct` — the " <>
                 "pair names a decoder that does not exist, so this arm is measuring nothing."

        # DELIBERATELY intersected with the file-global union first. A key nothing
        # in the package declares is the UNREAD arm's business, and reporting it
        # here too would make one defect red two arms and invite a reader to
        # allowlist it in the wrong one. The two arms are disjoint by construction:
        # UNREAD = emitted - all; OFF-STRUCT = (emitted AND all) - own.
        actual =
          pair
          |> emitted()
          |> Map.fetch!(:keys)
          |> MapSet.intersection(all)
          |> MapSet.difference(own)

        %{pair: pair, actual: actual, expected: allowed(pair.name, :off_struct)}
      end

    moved = Enum.reject(rows, &(&1.actual == &1.expected))

    report =
      Enum.map_join(rows, "\n", fn %{pair: pair, actual: a, expected: e} ->
        newly = MapSet.difference(a, e)
        gone = MapSet.difference(e, a)

        status =
          cond do
            MapSet.size(newly) == 0 and MapSet.size(gone) == 0 -> "ok"
            true -> "MOVED  newly laundered: #{fmt(newly)}  no longer laundered: #{fmt(gone)}"
          end

        "  #{String.pad_trailing(pair.name, 34)} -> #{String.pad_trailing(pair.go, 20)} #{status}"
      end)

    assert moved == [], """
    the OFF-STRUCT set moved.

    NEWLY LAUNDERED means: emitted, decoded by SOME struct in the package but NOT
    by its own paired struct. The file-global UNREAD arm greens it while
    `json.Unmarshal` drops it on the floor. Declare the tag on the paired struct,
    or allowlist it with a reason.

    NO LONGER LAUNDERED means: allowlisted, but the paired struct now declares it
    — DELETE the allowlist row.

    All #{length(rows)} pairs, including the clean ones:

    #{report}
    """
  end

  # ANTI-VACUITY FOR THE ARM ABOVE, and the preserved substance of the two D260
  # spot-guards it replaced. The arm is only worth running if the file-global
  # union is genuinely blind — if no emitted key were ever declared by a second
  # struct, `all` and `own` would agree and the arm could never bite anything.
  #
  # Both collisions below are the ORIGINAL D260 findings, kept as measurements
  # rather than as prose. If either stops holding, the blind spot has MOVED and
  # the arm above needs re-deriving before it is trusted.
  test "the file-global union is genuinely blind — the collisions this arm exists for are REAL" do
    src = Go.source(@cloudclient)

    # D260 as first measured: `census/3` emits `in_flight`, and an unrelated
    # struct declares that name, so the union would have greened DeployCensus
    # carrying no such field at all.
    assert "in_flight" in Go.struct_tags(src, "RolloutState"),
           "RolloutState no longer declares in_flight — re-derive D260's blind spot before " <>
             "trusting the union on any cohort key."

    # D260 one struct over (dr-w19-s7): the FLEET struct declares `live`, which
    # is what blinded the union to `DeployCensusSite` carrying no Live at all.
    assert "live" in Go.struct_tags(src, "DeployCensus"),
           "DeployCensus no longer declares `live` — re-derive this blind spot before trusting " <>
             "the union on any per-site key."

    # And the general property, measured rather than argued: at least one pair
    # emits a key that a DIFFERENT struct also declares. That is the whole
    # premise of this arm, and a tree where it stopped being true would make the
    # arm a green that proves nothing.
    all = Go.all_tags(src)

    collisions =
      for pair <- @pairs,
          own = Go.struct_tags(src, pair.go),
          own != nil,
          key <- MapSet.intersection(emitted(pair).keys, all),
          key in own,
          Enum.count(struct_owners(src, key)) > 1,
          do: {pair.go, key}

    assert collisions != [],
           "no emitted key is declared by more than one struct anywhere in internal/cloudclient. " <>
             "The file-global union is no longer blind, so the OFF-STRUCT arm cannot bite — " <>
             "re-derive its premise before believing its green."
  end

  # A FIELDLESS struct is the shape that made the scanner read past its own
  # closing brace and report the NEXT struct's tags under the empty struct's
  # name (dr-w34-followup-struct-tags-fallthrough, MEASURED not predicted). The
  # fixture puts the fieldless struct BETWEEN two tagged ones on purpose: the
  # `before` struct proves the scanner is not simply returning empty for
  # everything, and the `after` struct is the one whose tags used to be stolen.
  test "SCANNER: a fieldless struct is EMPTY, and its neighbours' tags are not attributed to it" do
    fixture = """
    type FixtureBefore struct {
    \tAlpha string `json:"alpha"`
    }

    type FixtureEmptyBraces struct {
    }

    type FixtureEmptyOneLine struct{}

    type FixtureAfter struct {
    \tOmega string `json:"omega"`
    }

    type FixtureNested struct {
    \tInner struct {
    \t\tDeep string `json:"deep"`
    \t} `json:"inner"`
    }
    """

    # The neighbours are read correctly — without this the empties below would
    # be a green with no subject.
    assert Go.struct_tags(fixture, "FixtureBefore") == MapSet.new(["alpha"])
    assert Go.struct_tags(fixture, "FixtureAfter") == MapSet.new(["omega"])

    # THE FINDING. Both spellings gofmt can produce for a fieldless struct.
    assert Go.struct_tags(fixture, "FixtureEmptyBraces") == MapSet.new(),
           "a fieldless struct reported tags — the scanner ran past its own closing brace and " <>
             "attributed a NEIGHBOUR's tags to it, which is how a PHANTOM red names the wrong struct."

    assert Go.struct_tags(fixture, "FixtureEmptyOneLine") == MapSet.new()

    # The stolen set was specifically the NEXT struct's, so name it.
    refute "omega" in Go.struct_tags(fixture, "FixtureEmptyBraces")
    assert Go.struct_fields(fixture, "FixtureEmptyBraces") == MapSet.new()

    # A struct's own body still reaches its NESTED braces: only a column-0 `}`
    # terminates it, so the guard above did not buy emptiness with blindness.
    assert Go.struct_tags(fixture, "FixtureNested") == MapSet.new(["inner", "deep"])

    # An absent struct is still nil, not empty — the pair arms above tell those
    # two apart and refuse the first.
    assert Go.struct_tags(fixture, "FixtureNotThere") == nil
  end

  # ---------------------------------------------------------------------------
  # THE SITE ARM: the census can lose a SITE, not only the LAST site of a name
  # ---------------------------------------------------------------------------

  test "SITE: the arm's corpus is EXACTLY the declared non-test sources" do
    assert Go.sources(@cloudclient) == @cloudclient_sources, """
    the SITE arm's corpus moved: internal/cloudclient now compiles a different set of
    non-test sources than `@cloudclient_sources` declares.

      declared: #{Enum.join(@cloudclient_sources, ", ")}
      on disk:  #{Enum.join(Go.sources(@cloudclient), ", ")}

    Every multiplicity in `@go_tag_sites` is exact only for the pinned set. Re-measure
    the register and `@go_tag_pinned` against the new corpus before pinning it here —
    a widened corpus that keeps the old numbers is an arm measuring something else.
    """
  end

  test "SITE: every tag name declared more than once is registered at its EXACT multiplicity" do
    src = Go.source(@cloudclient)
    sites = Go.tag_sites(src)

    # ANTI-VACUITY, both failure modes of a scanner that stopped scanning. A
    # broken site regex reports an empty (or narrower) map and every row below
    # would then red as "gone" rather than passing — but a map that is merely
    # SHAPED right proves nothing, so pin the two properties that only a working
    # frequency scan can have:
    #   1. it sees the same vocabulary the name scanner does, and
    #   2. it actually carries multiplicity rather than collapsing to a set.
    assert MapSet.new(Map.keys(sites)) == Go.all_tags(src),
           "the SITE scanner and the NAME scanner disagree about the vocabulary — the " <>
             "SCANNER is broken, not the corpus."

    assert Enum.sum(Map.values(sites)) > map_size(sites),
           "every tag name counts exactly once — `tag_sites/1` has collapsed to a set and " <>
             "the SITE arm is measuring vocabulary again."

    actual = sites |> Enum.filter(fn {_name, count} -> count > 1 end) |> Map.new()

    assert actual == @go_tag_sites, """
    the tag SITE register moved.

      sites LOST (a decoder stopped declaring a name it still declares elsewhere —
      this is the blindness the arm exists for, and the name floor CANNOT see it):
        #{fmt_sites(moved(@go_tag_sites, actual, &>/2))}

      sites GAINED (a new declaration of an existing name — it rides free on the
      NAME union, so `@go_tag_pinned` does not move; bump the row here):
        #{fmt_sites(moved(@go_tag_sites, actual, &</2))}

      newly duplicated (a name that was declared once and now is not):
        #{fmt_sites(Map.drop(actual, Map.keys(@go_tag_sites)))}

      no longer duplicated (down to a single site — DELETE the row; the name
      floor covers it from here):
        #{fmt_sites(Map.drop(@go_tag_sites, Map.keys(actual)))}
    """
  end

  test "SITE: the name floor and the multiplicity register PARTITION every tag site" do
    # The totality claim, made checkable. Sites of once-declared names are
    # covered by `@go_tag_pinned`; sites of repeatedly-declared names by
    # `@go_tag_sites`. If those two classes reconstruct the measured site total,
    # nothing in the package is outside both — so no tag site can be deleted
    # without one of the two arms reddening. If they do not, one of the two
    # numbers was edited without the other and the coverage claim is void.
    singles = @go_tag_pinned - map_size(@go_tag_sites)
    expected = singles + Enum.sum(Map.values(@go_tag_sites))
    actual = Enum.sum(Map.values(Go.tag_sites(Go.source(@cloudclient))))

    assert actual == expected, """
    #{actual} tag site(s) found in internal/cloudclient, but `@go_tag_pinned` (#{@go_tag_pinned} names)
    and `@go_tag_sites` (#{map_size(@go_tag_sites)} duplicated names, #{Enum.sum(Map.values(@go_tag_sites))} sites)
    together account for #{expected}.

    The floor and the register have drifted apart: one was bumped and the other was not,
    and until they agree the "no site can be deleted silently" claim is NOT in force.
    Re-measure BOTH by the 999-technique on this tree; never by arithmetic.
    """

    # The register's own definition, or the partition is not a partition: a row
    # of 1 would be a site claimed by BOTH classes and counted twice above.
    assert Enum.filter(@go_tag_sites, fn {_name, count} -> count < 2 end) == [],
           "`@go_tag_sites` registers a name at fewer than 2 sites — that site belongs to " <>
             "`@go_tag_pinned`'s class, and registering it here double-counts the partition."
  end

  # ---------------------------------------------------------------------------
  # The two arms
  # ---------------------------------------------------------------------------

  test "UNREAD: every emitted key is decoded somewhere in internal/cloudclient, or allowlisted" do
    all = Go.all_tags(Go.source(@cloudclient))

    for pair <- @wire_pairs do
      actual = MapSet.difference(emitted(pair).keys, all)
      expected = allowed(pair.name, :unread)

      assert actual == expected, """
      #{pair.name}: the UNREAD set moved.

        newly unread (emitted, decoded by NOBODY — declare a json tag, or allowlist it):
          #{fmt(MapSet.difference(actual, expected))}
        no longer unread (allowlisted but now decoded — DELETE the allowlist row):
          #{fmt(MapSet.difference(expected, actual))}
      """
    end
  end

  # THE THIRD ARM: DECODED, BUT NEVER RENDERED (dr-w27-s2, PlatformDelivery
  # only — SiteDeployment is dr-w23-s6's).
  #
  # The UNREAD arm asks whether Go declares the key. That is one hop short of the
  # thing an operator actually experiences: `transition` could have been declared
  # tomorrow, decoded correctly, and still never printed — and every assertion in
  # this file would have stayed green while the rollback verdict remained
  # invisible on the only surface anybody uses.
  #
  # The scan's bound is in the moduledoc and is not restated here: honest about
  # ABSENCE, optimistic about PRESENCE. The declared set below is a REPORT of
  # today's tree, not a blessing — each entry names what a reader cannot see.
  # Both sets emptied by dr-w27-bl-decoded-but-never-rendered-sha: the reader
  # now renders `d.SHA` (per-row identity), `page.SHA` (the filter echo) and
  # `page.Limit` (the clamped window). An entry re-appears here only when a
  # decoded field stops reaching the render — and it must arrive with a stated
  # reason, not as a shrug.
  @never_rendered %{
    "PlatformDelivery" => {"d", []},
    "DeliveriesPage" => {"page", []}
  }

  test "RENDER: every decoded delivery field reaches the human render, or is DECLARED unrendered" do
    src = Go.source(@cloudclient)
    reader = File.read!(@deliveries_reader)

    for {struct, {var, declared}} <- @never_rendered do
      fields = Go.struct_fields(src, struct)
      assert fields, "internal/cloudclient declares no `type #{struct} struct`"

      rendered = Enum.filter(fields, &Regex.match?(~r/\b#{var}\.#{&1}\b/, reader))
      unrendered = MapSet.difference(fields, MapSet.new(rendered))

      # ANTI-VACUITY: a regex that stopped matching reports EVERY field as
      # unrendered, and a `reader` that failed to load would report the same. Two
      # fields whose render is asserted in Go bytes must be found, or the scanner
      # is what broke, not the reader.
      for anchor <- ~w(Deliveries Count), anchor in fields do
        assert anchor in rendered,
               "the render scan lost `#{var}.#{anchor}` — the SCANNER is broken, not the reader"
      end

      assert unrendered == MapSet.new(declared), """
      #{struct}: the DECODED-BUT-NEVER-RENDERED set moved.

        newly unrendered (decoded and no longer printed — an operator cannot see it):
          #{fmt(MapSet.difference(unrendered, MapSet.new(declared)))}
        now rendered (declared unrendered but the reader prints it — DELETE the declaration):
          #{fmt(MapSet.difference(MapSet.new(declared), unrendered))}
      """
    end
  end

  test "PHANTOM: every decoded key is emitted by its paired serializer, or allowlisted" do
    src = Go.source(@cloudclient)

    for pair <- @wire_pairs do
      actual = MapSet.difference(Go.struct_tags(src, pair.go), emitted(pair).keys)
      expected = allowed(pair.name, :phantom)

      assert actual == expected, """
      #{pair.name} -> #{pair.go}: the PHANTOM set moved.

        new phantom (declared by Go, emitted by nobody — it decodes to a zero value forever):
          #{fmt(MapSet.difference(actual, expected))}
        no longer phantom (allowlisted but now emitted — DELETE the allowlist row):
          #{fmt(MapSet.difference(expected, actual))}
      """
    end
  end

  # ---------------------------------------------------------------------------
  # SIDE C — the third arm: a column no wire ever carries
  # ---------------------------------------------------------------------------
  # `{payload, key, reason}` — one arm, so no arm column. Reason REQUIRED and it
  # must name a tracker, exactly like @known_open above.
  #
  # THE *_encrypted CLASS IS ONE RULE, NOT FIVE ROWS (`credential_class/1`
  # below): a column whose name ends in `_encrypted` holds a credential and must
  # never reach a wire, and writing that ruling out once per column would be five
  # copies of one sentence that drift apart — and, worse, would make ADDING a
  # sixth encrypted column a red that a builder clears by pasting the sentence
  # again. The rule is applied over the schema's OWN fields, so if an
  # `*_encrypted` column ever becomes EMITTED the set-equality below reds
  # ("no longer unserialized") rather than blessing a credential onto the wire.
  #
  # THE THREE COMMIT_* ROWS THAT USED TO OPEN THIS LIST ARE GONE, and their
  # absence is the arm's first receipt. `commit_distance`, `commit_ancestry` and
  # `commit_distance_checked_at` were the headline hole this arm was built to
  # name; dr-w24-s2 wired all three into `barkpark_json/6` in the SAME WAVE, so
  # the rows died in the same commit as the emit, exactly as the arm's own
  # refusal text demands ("no longer unserialized … DELETE the allowlist row").
  # The arm closed a hole and then deleted its own paperwork; that is what it is
  # supposed to do.
  @schema_allowlist [
    {"barkpark_json/6", "template",
     "RULED — bootstrap custody. The schema comment states these ride the Vault encrypt-at-rest seam and are NEVER serialized in barkpark_json; they are revealed only through the team-admin-gated /bootstrap route."},
    {"barkpark_json/6", "bootstrap_workspace",
     "RULED — bootstrap custody, same /bootstrap route and same ruling as template above."},
    {"barkpark_json/6", "bootstrap_project",
     "RULED — bootstrap custody, same /bootstrap route and same ruling as template above."},
    {"barkpark_json/6", "bootstrap_dataset",
     "RULED — bootstrap custody, same /bootstrap route; its two token siblings need no row at all, they are carried by the *_encrypted class rule."},
    {"barkpark_json/6", "vercel_project_id",
     "RULED — zero-paste Vercel handoff (task-4e4a53b101a97051). The schema comment says plainly it is NEVER serialized in barkpark_json and is revealed through the team-admin-gated claim route instead."},
    {"barkpark_json/6", "vercel_deploy_url",
     "RULED — same custody as vercel_project_id above; display state for the claim page, not a fleet-row vital."},
    {"barkpark_json/6", "vercel_claim_minted_at",
     "RULED — the 24h-expiry stamp of the ENCRYPTED claim code. Emitting it without the code it dates would be a countdown to nothing."},
    # THE `suspended_at` ROW IS GONE, and its death is this arm's second
    # receipt. It read "dr-w24-s4 KNOWN OPEN — `suspended` and `suspended_reason`
    # ARE emitted, so `bp` can say a box is suspended and why but never SINCE
    # WHEN". cch-w54-bl wired it into `barkpark_json/6`, so the row died in the
    # same commit as the emit, exactly as the arm's own refusal text demands.
    # The three commit_* rows went the same way in dr-w24-s2. That is twice now
    # that this list has shrunk by a fix rather than grown by a discovery.
    {"barkpark_json/6", "apply_arming",
     "dr-w24-s4 KNOWN OPEN, and the arm found it on its own first run against this tree. The ARMING verdict (armed | unarmed | NULL = not measured) does reach a wire — `operator_fleet_json/1` (router.ex:10377) emits it on the operator arming roster — but NOT the fleet row every `bp cloud` reader decodes, and `grep -rn apply_arming internal/` is EMPTY, so no Go struct decodes it from either route. `operator_fleet_json/1` is not a censused pair, so no arm in this file can say that second half; this row is where it is written down."},
    {"barkpark_json/6", "apply_arming_checked_at",
     "dr-w24-s4 KNOWN OPEN — the freshness stamp of apply_arming, same custody and same measurement as its twin above. Without it an `unarmed` verdict cannot be told from one taken a month ago, which is the whole reason the column exists beside the verdict."},
    {"barkpark_json/6", "autoupdate_asked_release",
     "RULED — the rollout worker's own note of what it asked a server in flight for. A person reads it in the rollout's `halted_reason`, when it matters: the server did not get there."},
    {"barkpark_json/6", "studio_callback_urls",
     "RULED — the external-Studio sign-in allowlist (task-74c3c0ab88eb4f53) has its own route, GET /v1/barkparks/:id/studio-callbacks, decoded by cloudclient.StudioCallbacks; the fleet row does not need it on every poll."},
    {"barkpark_json/6", "updated_at",
     "RULED — deliberately off the wire: it moves on every hourly status poll, so a renderer diffing it would report 'something changed' about a box nothing happened to. `inserted_at` IS emitted, under its wire name created_at."},
    {"site_deployment_json/3", "build_sha256",
     "dr-w12-bl-box-build-writes-no-digest KNOWN OPEN (charter D188) — the sha256 of the release tree the box measured through `current` AFTER SWITCH committed. Its reader THIS wave is server-side and per-row: `Sites.Deploy.artifact_receipt/1` compares it against the box's independent STAGE-time reading and refuses to record the deployment live when the two disagree. `site_deployment_json/3` lives in router.ex, a 15k-line shared registry file outside this task's fence, and emitting it also needs a `SiteDeployment` Go struct field (internal/cloudclient) or `json.Unmarshal` silently drops it — both are the follow-up, and this row is where that is written down."},
    {"site_deployment_json/3", "claim_worker",
     "dr-w24-s4 KNOWN OPEN — which builder claimed this deployment. Lease bookkeeping today; it becomes a wire vital the moment two builders can race, which is the failure mode this epic exists for."},
    {"site_deployment_json/3", "claimed_at",
     "dr-w24-s4 KNOWN OPEN — the lease stamp, twin of claim_worker. A build stuck in `building` cannot be told from a fresh one without it."},
    {"site_deployment_json/3", "claim_epoch",
     "dr-w24-s4 KNOWN OPEN — the CAS counter of the claim; same lease bookkeeping as its two twins above."},
    {"site_deployment_json/3", "coalesced_attempts",
     "dr-w18-s5 KNOWN OPEN, ONE ROW DOWN. The census AGGREGATE of this column is already an @known_open :unread row; the per-deployment COLUMN is unserialized as well, so a single site's row cannot show how many publishes joined the build it is looking at."},
    {"site_deployment_json/3", "coalesced_last_at",
     "dr-w18-s5 KNOWN OPEN — the last coalesced attempt's stamp, twin of coalesced_attempts."},
    {"site_deployment_json/3", "graced_poll_refusals",
     "dr-bl-w8-graced-deploys-are-uncounted KNOWN OPEN — how many transient box 5xx this run's poll loop swallowed. The column exists so the SAVES stop being invisible (`forget_graced_refusals/1` drops the in-memory tally on every reaching poll, i.e. on every grace that worked), and its reachable surface this wave is the NAMED QUERY `Registry.deploy_grace_census/3`, not the per-deployment wire: `site_deployment_json/3` lives in router.ex, outside this task's fence. Emitting it is the follow-up, and this row is where that is written down."},
    {"site_deployment_json/3", "graced_start_retries",
     "dr-bl-w8-graced-deploys-are-uncounted KNOWN OPEN — how many START triggers were retried across an untyped 5xx, twin of graced_poll_refusals and the arm that recorded NOTHING in any outcome before this wave. Same custody, same fence, same follow-up."},
    {"site_deployment_json/3", "last_graced_at",
     "dr-bl-w8-graced-deploys-are-uncounted KNOWN OPEN — when the most recent grace of either kind happened. Without it a nonzero count cannot be told from one taken weeks ago; same reason `apply_arming_checked_at` sits beside its verdict two arms up."},
    {"site_deployment_json/3", "deferral_scheduled_s",
     "dr-bl-deferral-scheduled-vs-actual-gap KNOWN OPEN — the window the backoff ladder ASKED for on the interval this deferral closes. Its reachable surface this wave is the NAMED READER `DeployLedger.DeferralPacing.report/1`, not the per-deployment wire: `site_deployment_json/3` lives in router.ex, outside this task's fence, exactly as `graced_poll_refusals` records three rows up. Emitting it is the named follow-up (server key + `cloudclient.Deployment` field + rendered line, the D136 rule), and this row is where that is written down."},
    {"site_deployment_json/3", "deferral_actual_gap_s",
     "dr-bl-deferral-scheduled-vs-actual-gap KNOWN OPEN — the gap that ACTUALLY elapsed on that same interval, twin of deferral_scheduled_s. The two are only useful as a PAIR (their ratio is the measurement), so they share one custody and one follow-up; shipping one to the wire without the other would put a numerator on a page with no denominator."},
    {"site_deployment_json/3", "box_refusal_code",
     "dr-w4-bl-deferral-raw-column-ambiguous KNOWN OPEN — the box's OWN refusal code word, recorded off the decoded 409 envelope so a deferral's class stops being read out of forgeable bytes. Its reachable surface this wave is `DeployLedger.classify/1` itself (the deferred arm prefers this column over the prose), not the per-deployment wire: `site_deployment_json/3` lives in router.ex, outside this task's fence, exactly as `deferral_scheduled_s` and the grace trio record above. Emitting it is the named follow-up (server key + `cloudclient.Deployment` field + rendered line, the D136 rule), and this row is where that is written down. It is worth emitting: it is the ONE field that says whether the box named the cause of a deferral or the ledger inferred it."},
    {"site_deployment_json/3", "demand_class",
     "dr-w13-bl-demand-needs-a-label-before-a-cut (charter D206) KNOWN OPEN — WHOSE DEMAND this build served (customer | platform | unclassified), stamped at create from the site's own class. Its reachable surface this wave is the NAMED READER `Registry.DemandCensus.census/1`, not the per-deployment wire: `site_deployment_json/3` lives in router.ex, outside this task's fence, exactly as `deferral_scheduled_s` and the grace trio record above. Emitting it is the named follow-up (server key + `cloudclient.Deployment` field + rendered line, the D136 rule), and this row is where that is written down."},
    {"site_deployment_json/3", "delivery_id",
     "RULED — GitHub's X-GitHub-Delivery header (dwb-18). A webhook idempotency key, never a fact about the build; it exists so a redelivered push mints at most one Deployment."},
    {"site_deployment_json/3", "preview_slug",
     "RULED — the sanitized DNS LABEL behind preview_host (gh-6). `preview_host` is the full name a reader can click, and it is on the wire (allowlisted UNREAD, one arm over); the label is the host minus the base domain and carries nothing the host does not."},
    {"PlatformDelivery.to_json/1", "id",
     "dr-w24-s4 KNOWN OPEN — the row's own identity, absent from to_json/1. Nothing can reference one specific delivery today; the slice that gives this payload a READER should give it an id."},
    {"PlatformDelivery.to_json/1", "inserted_at",
     "RULED — emitted under its wire name `recorded_at`. A rename, not a hole, exactly like barkpark_json's created_at; the census compares NAMES, so a rename must be ruled once rather than chased."}
  ]

  # THE SIDE-C FLOORS, MEASURED BY THE 999-TECHNIQUE (set both to 999, read the
  # two refusal lines, commit the numbers they printed) — never derived by
  # arithmetic. This file's moduledoc records four separate occasions where the
  # arithmetic guess was wrong in BOTH directions, and Side C is worse than the
  # wire arms for guessing: a pair's schema and its serializer overlap by an
  # amount no field count predicts.
  #
  #   * @schema_field_floor      — every column Side C COLLECTS, over the three
  #     schema-declaring pairs. It is the SCHEMA-side anti-vacuity floor, and it
  #     is the one the serializer-side `walker: :broken` device cannot provide:
  #     neutering the serializer makes the unserialized count EXPLODE (loud),
  #     while a schema whose fields stop being collected makes it COLLAPSE toward
  #     zero — a clean-looking green over a table nobody measured any more. A
  #     macro-generated schema is the live version of that mutation.
  #   * @schema_unserialized_floor — the columns with no emitted key, allowlist
  #     included. It moves DOWN when a hole is closed, which is the point: wiring
  #     one commit_* column into `barkpark_json/6` moves it and forces the
  #     allowlist row's deletion in the SAME commit.
  #
  # BOTH NUMBERS ARE RE-MEASURED ON THIS TREE, not carried from the branch this
  # arm was written on (2026-08-08, several hundred commits back). Both pins were
  # set to 999 and the two refusal lines read back verbatim:
  #
  #     103 schema column(s) collected, floor is EXACTLY 999 …
  #     25 unserialized column(s), floor is EXACTLY 999 …
  #
  # THE HISTORY, because both moved for reasons worth knowing:
  #   * @schema_unserialized_floor went 26 -> 23 when dr-w24-s2 wired the three
  #     commit_* keys into `barkpark_json/6` — DOWN, because a hole closed, and
  #     the three allowlist rows died in the same commit as the emit.
  #   * It went 23 -> 25 on the rebase, and the arm named the cause ITSELF on its
  #     first run against today's tree: `apply_arming` and `apply_arming_checked_at`
  #     (#13003, landed the same day as this reland) are columns `barkpark_json/6`
  #     does not carry. That is the arm doing its job on a hole it was not built
  #     for, FOURTEEN DAYS after it was written (2026-08-08 -> 2026-08-22). See their rows above.
  #   * It went 25 -> 24 when cch-w54-bl wired `suspended_at` into
  #     `barkpark_json/6` — DOWN again, and for the same reason as the first
  #     move: a hole closed and its allowlist row died in the same commit as the
  #     emit. Side C has now named two holes that got fixed (commit_* and
  #     suspended_at) and found two it was not built for (the apply_arming
  #     pair). It is not a rubber stamp in either direction.
  #   * @schema_field_floor went 95 -> 103: eight columns joined the three
  #     censused schemas in the interval. It is measured, never derived — a bound
  #     computed from what it bounds can never red.
  # 104 -> 107 (site-spawner node slot truth): the `deployments` schema gains
  # `slot`, `port` and `health_exit_code`. `@schema_unserialized_floor` does NOT
  # move — all three are serialized in the same commit, which is the point.
  # MEASURED: the SERIALIZER-SIDE arm's neutered-walker assertion printed
  # `left: 106`, which IS the full schema population by construction.
  # 107 -> 110 (dr-bl-w8-graced-deploys-are-uncounted): the `deployments` schema
  # gains `graced_poll_refusals`, `graced_start_retries` and `last_graced_at`.
  # `@schema_unserialized_floor` DOES move this time, 24 -> 27, and that is the
  # honest record: unlike the node-slot trio, these three are NOT serialized in
  # the same commit — `site_deployment_json/3` lives in router.ex, outside that
  # task's fence, so the emit is a named follow-up and the three allowlist rows
  # above carry the tracker. A floor that stayed at 24 would have required
  # pretending they were emitted.
  # MEASURED, not derived: the SERIALIZER-SIDE arm's un-allowlisted run printed
  # `27 unserialized column(s)` and the SCHEMA-SIDE arm printed
  # `110 schema column(s) collected`.
  # 110 -> 112 (dr-bl-deferral-scheduled-vs-actual-gap): the `deployments` schema
  # gains `deferral_scheduled_s` and `deferral_actual_gap_s`.
  # `@schema_unserialized_floor` moves 27 -> 29 for the SAME reason the grace
  # trio moved it — `site_deployment_json/3` lives in router.ex, outside that
  # task's fence, so the emit is a named follow-up and the two allowlist rows
  # above carry the tracker. The columns DO have a reader this wave
  # (`DeployLedger.DeferralPacing.report/1`); this arm measures the WIRE, and a
  # floor that stayed at 27 would have claimed a wire key that does not exist.
  # MEASURED, not derived: the SERIALIZER-SIDE arm's un-allowlisted run printed
  # `29 unserialized column(s)` and the SCHEMA-SIDE arm printed
  # `112 schema column(s) collected`.
  # 112 -> 113 (dr-w29-bl-serving-since-has-no-basis-column, #17401, now ON
  # MAIN): the `platform_deliveries` schema gains `serving_since_basis`.
  # `@schema_unserialized_floor` did NOT move off 29: the column is emitted by
  # `PlatformDelivery.to_json/1` in the same commit that declares it.
  # 113 -> 114 (dr-w13-bl-demand-needs-a-label-before-a-cut): the `deployments`
  # schema gains `demand_class`. `@schema_unserialized_floor` moves 29 -> 30 for
  # the SAME reason the deferral pair and the grace trio moved it —
  # `site_deployment_json/3` lives in router.ex, outside that task's fence, so
  # the emit is a named follow-up and the allowlist row above carries the
  # tracker. The column DOES have a reader this wave
  # (`Registry.DemandCensus.census/1`); this arm measures the WIRE, and a floor
  # that stayed at 29 would have claimed a wire key that does not exist.
  # `sites.demand_class` lands in the same commit and moves NEITHER pin: `sites`
  # is not one of the three censused schema pairs, so no arm in this file can
  # see it.
  # RE-MEASURED 2026-09-10 on THIS tree merged with origin/main at
  # 265876e74 (which already carries #17401's +1): the SCHEMA-SIDE arm printed
  # `114 schema column(s) collected` and the SERIALIZER-SIDE arm printed
  # `30 unserialized column(s)`. The pre-merge measurement said 113/30 and is
  # VOID — it was taken against a main without `serving_since_basis`.
  # dr-w12-bl-box-build-writes-no-digest (charter D188) moves BOTH pins by
  # exactly one: `deployments.build_sha256` joins the schema side (114 -> 115)
  # and, being deliberately off the wire, the unserialized side too (30 -> 31).
  # Its @schema_allowlist row below carries the reason.
  # dr-w4-bl-deferral-raw-column-ambiguous moves BOTH pins by exactly one:
  # `deployments.box_refusal_code` joins the schema side (115 -> 116) and, being
  # deliberately off the wire this wave (`site_deployment_json/3` is in
  # router.ex, outside the fence), the unserialized side too (31 -> 32). Its
  # @schema_allowlist row below carries the reason and names the follow-up.
  # MEASURED on this tree with the 999-technique, never derived: both floors set
  # to 999 and the refusals printed `116 schema column(s) collected` and
  # `32 unserialized column(s)`.
  # 116 -> 118 (dr-w21-bl-route-decision-reaches-no-plane, charter D608): the
  # `deployments` schema gains `route_status` and `route_detail`.
  # `@schema_unserialized_floor` does NOT move, and that is the point of landing
  # them together — `deployment_json/1` emits both in the SAME commit that
  # declares them, so neither is ever a hole. A serializer-less version of this
  # change would have moved that floor 32 -> 34, which is the arm doing its job.
  # MEASURED on this tree by the PIN CO-EDIT / SCHEMA-SIDE arms, which printed
  # `118 schema column(s) collected` while the unserialized arm stayed at 32 —
  # never derived by adding two to the old number.
  # 118 -> 119 (task-92b443a2c78a914f, a failed self-update's phase + tail): `barkparks` gains `update_last_failure`.
  # `@schema_unserialized_floor` does NOT move: `barkpark_json/6` emits it in
  # the same commit. MEASURED by the SCHEMA-SIDE arm ("119 schema column(s)").
  # 119 -> 120 and 32 -> 33 (task-74c3c0ab88eb4f53): `barkparks` gains
  # `studio_callback_urls`, allowlisted off `barkpark_json/6` (its own route
  # reads it). MEASURED by the SCHEMA-SIDE and SERIALIZER-SIDE arms.
  # 120 -> 121 and 33 -> 34: `barkparks` gains `autoupdate_asked_release`,
  # allowlisted off `barkpark_json/6`. MEASURED by the SCHEMA-SIDE and
  # SERIALIZER-SIDE arms.
  @schema_field_floor 121
  @schema_unserialized_floor 34

  # THE MIS-PAIR TRIPWIRE. Name-guessing a serializer is a live hazard:
  # `delivery_json/1` (router.ex:9809) is the NOTIFICATIONS delivery serializer,
  # not the platform-delivery one, and pairing it to `platform_deliveries`
  # manufactured TEN false holes out of ELEVEN columns — an allowlist of pure
  # noise that would then have to be maintained. A pair whose schema and
  # serializer barely intersect is a MIS-PAIR, not a wall of holes, and it must
  # say so. Measured on this tree: the three real pairs overlap by 35, 25 and 9
  # columns; the mis-pair overlaps by 2 (`id`, `inserted_at` — the two names
  # every Ecto row shares, which is exactly why a small floor is not enough).
  @mispair_min_overlap 5

  defp schema_fields(pair, opts), do: Schema.fields(pair.schema, opts)

  # `extra_emitted:` is the FIX-direction mutation: it runs the real assertion
  # against a payload that emits one more key, which is what landing the fix
  # looks like from Side C.
  defp emitted_keys(pair, opts) do
    MapSet.union(emitted(pair, opts).keys, MapSet.new(Keyword.get(opts, :extra_emitted, [])))
  end

  defp unserialized(pair, opts \\ []) do
    MapSet.difference(schema_fields(pair, opts).fields, emitted_keys(pair, opts))
  end

  defp total_unserialized(opts) do
    Enum.reduce(@schema_pairs, 0, fn p, acc -> acc + MapSet.size(unserialized(p, opts)) end)
  end

  defp total_schema_fields(opts) do
    Enum.reduce(@schema_pairs, 0, fn p, acc ->
      acc + MapSet.size(schema_fields(p, opts).fields)
    end)
  end

  defp credential_class(fields) do
    fields |> Enum.filter(&String.ends_with?(&1, "_encrypted")) |> MapSet.new()
  end

  defp allowed_unserialized(pair, fields) do
    explicit =
      @schema_allowlist
      |> Enum.filter(fn {p, _k, _r} -> p == pair.name end)
      |> Enum.map(fn {_p, k, _r} -> k end)
      |> MapSet.new()

    MapSet.union(explicit, credential_class(fields))
  end

  defp assert_paired!(pair, opts) do
    fields = schema_fields(pair, opts).fields
    shared = MapSet.intersection(fields, emitted_keys(pair, opts))

    assert MapSet.size(shared) >= @mispair_min_overlap, """
    #{pair.name} is MIS-PAIRED with #{pair.schema}.

      the schema declares #{MapSet.size(fields)} column(s); the serializer and the
      schema share only #{MapSet.size(shared)} name(s): #{fmt(shared)}

    Do NOT allowlist the difference — a pair this far apart is not a payload with
    holes, it is the wrong serializer. `delivery_json/1` is the NOTIFICATIONS
    serializer; `platform_deliveries` is written by `PlatformDelivery.to_json/1`.
    """
  end

  defp assert_schema_arm!(pair, opts) do
    assert_paired!(pair, opts)

    fields = schema_fields(pair, opts).fields
    actual = MapSet.difference(fields, emitted_keys(pair, opts))
    expected = allowed_unserialized(pair, fields)

    assert actual == expected, """
    #{pair.name} <- #{pair.schema}: the UNSERIALIZED set moved.

      newly unserialized (a column no serializer writes — emit it, or allowlist it
      with a reason that names its tracker):
        #{fmt(MapSet.difference(actual, expected))}
      no longer unserialized (allowlisted but now emitted — DELETE the allowlist
      row in the SAME commit as the emit):
        #{fmt(MapSet.difference(expected, actual))}
    """
  end

  test "UNSERIALIZED: every column of a paired schema is emitted by its serializer, or allowlisted" do
    for pair <- @schema_pairs, do: assert_schema_arm!(pair, [])
  end

  test "SIDE C's HEADLINE HOLE IS CLOSED — the three commit_* columns reach the wire" do
    # The arm was built to name `commit_distance`, `commit_ancestry` and
    # `commit_distance_checked_at`: written hourly on prod by UpdateStatusWorker,
    # read by nobody, and INVISIBLE to both wire arms (not emitted, so UNREAD
    # could not see them; not declared in Go, so PHANTOM could not either).
    # dr-w24-s2 emitted all three in this same wave. This test is the receipt,
    # and it is a TRIPWIRE, not a memorial: delete the emission and it reds.
    emitted_keys = emitted(barkpark()).keys
    unserialized_now = unserialized(barkpark())
    go_tags = Go.all_tags(Go.source(@cloudclient))

    for column <- ~w(commit_distance commit_ancestry commit_distance_checked_at) do
      assert column in emitted_keys,
             "`#{column}` left the wire. It is written hourly by UpdateStatusWorker and was " <>
               "unreadable by any operator until dr-w24-s2 emitted it; re-emit it, or " <>
               "re-open its @schema_allowlist row with a reason."

      refute column in unserialized_now
      assert column in go_tags, "`#{column}` is emitted but no Go struct decodes it any more"
    end
  end

  test "SIDE C STILL NAMES A HOLE THE WIRE ARMS STRUCTURALLY CANNOT SEE" do
    # The arm is only worth its floors if it is still measuring something. A
    # column the PAIR's serializer does not write is in NEITHER of the two wire
    # input sets this file compares — the pair's emitted keys and the paired Go
    # struct's tags — so neither UNREAD nor PHANTOM can name it, however loudly
    # it is missing.
    #
    # THE EXAMPLE MOVED, AND THE MOVE IS THE POINT. It was `suspended_at`:
    # emitted by nothing, so `bp` could say a box was suspended and why but
    # never SINCE WHEN. cch-w54-bl closed that one, this test refused until its
    # allowlist row was deleted, and the example had to be re-chosen from the
    # live list rather than the test quietly deleted.
    #
    # `apply_arming` is a STRICTLY WEAKER hole than the one it replaces, and the
    # difference is stated here rather than smoothed over: it is not emitted by
    # nothing. `operator_fleet_json/1` carries it on the operator arming roster
    # (GET /v1/operator/fleet). What it is missing from is the FLEET ROW every
    # `bp cloud` reader decodes, and `grep -rn apply_arming internal/` is still
    # EMPTY, so no Go struct decodes it from either route. `operator_fleet_json/1`
    # is not a censused pair, so no arm in this file can see that second
    # emitter — which is exactly why the column is invisible to UNREAD and
    # PHANTOM and visible only to Side C. If this example ever has to be
    # re-chosen again, prefer a column no serializer writes at all; if none
    # remains, say Side C has run out of holes deliberately rather than
    # weakening the example a third time.
    column = "apply_arming"

    assert column in unserialized(barkpark()),
           "`#{column}` is no longer unserialized — DELETE its @schema_allowlist row, the hole " <>
             "closed. If Side C has run out of holes entirely, say so deliberately rather than " <>
             "letting this test rot into a tautology."

    refute column in emitted(barkpark()).keys
    refute column in Go.all_tags(Go.source(@cloudclient))
  end

  test "SCHEMA-SIDE ANTI-VACUITY FLOOR: an extractor that stops collecting columns REFUSES" do
    assert total_schema_fields([]) == @schema_field_floor,
           "#{total_schema_fields([])} schema column(s) collected, floor is EXACTLY " <>
             "#{@schema_field_floor} — the SCHEMA extractor is broken (fewer: a declaration " <>
             "shape it does not match, e.g. a macro-generated field) or a column landed " <>
             "without the floor following it (more). Check Schema.declared/3 before touching " <>
             "the floor."

    # The mutation this floor exists for. It is NOT the serializer-side
    # `walker: :broken`: that one makes the unserialized count EXPLODE, while a
    # schema that stops being collected makes every arm go quietly green.
    assert_raise ExUnit.AssertionError, fn ->
      blind = total_schema_fields(schema_walker: :broken)
      assert blind == @schema_field_floor, "#{blind} schema column(s) collected"
    end

    assert total_schema_fields(schema_walker: :broken) == 0

    # And the disease in full: with the schema side neutered, EVERY pair's arm
    # goes green over a table nobody measured any more.
    for pair <- @schema_pairs do
      assert MapSet.size(unserialized(pair, schema_walker: :broken)) == 0
    end
  end

  test "SERIALIZER-SIDE ANTI-VACUITY FLOOR: the unserialized count is `==`, and it can lose" do
    assert total_unserialized([]) == @schema_unserialized_floor,
           "#{total_unserialized([])} unserialized column(s), floor is EXACTLY " <>
             "#{@schema_unserialized_floor} — measure it with the 999-technique, never derive " <>
             "it. `==`, never `>=`: this file's own history records a `>=` floor shipping one " <>
             "tag of slack silently."

    assert_raise ExUnit.AssertionError, fn ->
      broken = total_unserialized(walker: :broken)
      assert broken == @schema_unserialized_floor, "#{broken} unserialized column(s)"
    end

    # A neutered serializer makes EVERY column unserialized — the floor moves to
    # the full schema population, loudly, in the opposite direction from the
    # schema-side mutation above.
    assert total_unserialized(walker: :broken) == @schema_field_floor
  end

  test "THE FIX DIRECTION REDS TOO: emitting an allowlisted column forces its row's deletion" do
    # Not hypothetical and not a synthetic fixture: this runs the REAL assertion
    # over the REAL payload plus one key, which is exactly what wiring
    # `apply_arming` into `barkpark_json/6` would look like from Side C. The
    # allowlist row must die in the same commit as the emit — and it has now
    # happened for real TWICE: dr-w24-s2 emitted the three commit_* columns and
    # cch-w54-bl emitted `suspended_at`, and this arm refused each time until
    # the rows were deleted. The probe column is deliberately the SAME one the
    # Side C example above uses, so a fix that closes that hole cannot leave
    # this arm probing a column that is already emitted — a mutation that no
    # longer mutates raises nothing and this assert_raise would red, which is
    # the behaviour we want rather than a silent pass.
    error =
      assert_raise ExUnit.AssertionError, fn ->
        assert_schema_arm!(barkpark(), extra_emitted: ["apply_arming"])
      end

    message = Exception.message(error)
    assert message =~ "no longer unserialized"
    assert message =~ "apply_arming"
    assert message =~ "DELETE the allowlist"
  end

  test "MIS-PAIR TRIPWIRE: a wrongly paired serializer reds as MIS-PAIRED, not as ten holes" do
    # `delivery_json/1` is the NOTIFICATIONS delivery serializer. Paired to
    # `platform_deliveries` it shares only `id` and `inserted_at` and would
    # manufacture ten allowlist rows out of eleven columns.
    mispaired = %{
      name: "MIS-PAIR PROBE",
      file: @router,
      entry: {:delivery_json, 1},
      schema: @platform_delivery,
      go: nil
    }

    error = assert_raise ExUnit.AssertionError, fn -> assert_paired!(mispaired, []) end
    message = Exception.message(error)
    assert message =~ "MIS-PAIRED"
    assert message =~ "wrong serializer"

    # The real pair, same schema, passes the tripwire — so the tripwire is
    # measuring the PAIRING and not the schema.
    assert_paired!(platform_delivery(), [])
  end

  test "no censused schema carries an unreadable declaration" do
    for pair <- @schema_pairs do
      read = schema_fields(pair, [])

      assert read.unresolvable == [],
             "#{pair.name}: #{Enum.join(read.unresolvable, "; ")}"

      assert read.table != nil
      assert MapSet.size(read.fields) > 0
    end
  end

  test "every @schema_allowlist row names a real schema pair, carries a tracker, and is not a class copy" do
    names = Enum.map(@schema_pairs, & &1.name)

    for {payload, key, reason} = row <- @schema_allowlist do
      assert payload in names, "#{inspect(row)}: unknown (or schema-less) payload"
      assert is_binary(key) and key != ""
      assert byte_size(reason) > 40, "#{payload}/#{key}: a reason this short is not a ruling"

      # `dr-bl-…` is the SAME ledger's backlog prefix, not a second scheme: a row
      # adopted by `dr-backlog-never-started` keeps its wave in the id and gains
      # a `bl-` segment (`dr-bl-w8-graced-deploys-are-uncounted`). Without this
      # alternative the guard forces such a row to cite an id that does not
      # exist, which is worse than no citation.
      #
      # THE WAVE SEGMENT IS OPTIONAL ON A `bl-` ID, and that is a MEASURED
      # correction rather than a loosening: `dr-bl-deferral-scheduled-vs-actual-gap`
      # is a real ledger row (filed out of dr-w23-s7, adopted by
      # `dr-backlog-never-started`) whose id carries NO wave at all, so the
      # `w\d+` this pattern required would have forced a TRUE citation to be
      # rewritten into a false one. The guard's job is "name a tracker"; a wave
      # number was an accident of the four ids that happened to exist when it
      # was written.
      assert reason =~ ~r/dr-w\d+-[a-z0-9-]+|dr-bl-(w\d+-)?[a-z0-9-]+|task-[0-9a-f]+|RULED/,
             "#{payload}/#{key}: a row must name its tracker, or say RULED and why"

      # THE CLASS RULE IS ONE RULE. An explicit row for an `*_encrypted` column
      # would be a copy of `credential_class/1`, and copies drift.
      refute String.ends_with?(key, "_encrypted"),
             "#{payload}/#{key}: the *_encrypted credential class is ONE rule, not a row"
    end

    assert length(Enum.uniq(@schema_allowlist)) == length(@schema_allowlist)

    # The class rule is not decoration: it is carrying real columns today.
    covered =
      @schema_pairs
      |> Enum.flat_map(&(&1 |> schema_fields([]) |> Map.fetch!(:fields) |> credential_class()))
      |> Enum.uniq()

    assert length(covered) >= 4,
           "the *_encrypted class rule covers #{length(covered)} column(s) — if it ever covers " <>
             "none, delete the rule rather than keeping a rule that measures nothing"
  end

  # ---------------------------------------------------------------------------
  # The allowlist itself
  # ---------------------------------------------------------------------------

  test "every allowlist row names a real pair, a real arm, and carries a reason" do
    names = Enum.map(@pairs, & &1.name)

    for {payload, arm, key, reason} = row <- @allowlist do
      assert payload in names, "#{inspect(row)}: unknown payload"
      assert arm in [:unread, :phantom], "#{inspect(row)}: unknown arm"
      assert is_binary(key) and key != ""
      assert byte_size(reason) > 40, "#{payload}/#{key}: a reason this short is not a ruling"
    end

    assert length(Enum.uniq(@allowlist)) == length(@allowlist)
  end

  test "every KNOWN OPEN row names its tracker, and the two halves are disjoint" do
    # A bp task slug is a first-class tracker, not a second-class one. The regex
    # used to accept ONLY `dr-w11-payload-divergence-close` or a PR number, and
    # that is precisely how three rows came to cite PR #10014: a PR number was
    # the only citable thing, and a PR number keeps matching after the PR is
    # CLOSED with mergedAt null — a dead pointer that still reads as an owner.
    # A `<epic>-w<n>-…` slug points at the ledger, which carries a lifecycle.
    #
    # THE EPIC PREFIX IS NOT PART OF THE RULE, and pinning it was a bug this arm
    # carried from the day it was written: the regex read `dr-w\d+-…`, so it
    # accepted the deploy-reliability epic's slugs and NOTHING ELSE. The stated
    # rule is "name the task or PR that closes it" — an epic this file happens
    # not to have met yet is not a missing tracker. cch-w54-bl is the first row
    # from another epic (cloud-console-hardening) to land here and it was
    # refused while carrying a perfectly good slug, which is the wrong red: it
    # pressures the next author into citing a PR number instead, and a PR number
    # keeps matching after the PR is closed with mergedAt null — the exact dead
    # pointer the widening below exists to avoid.
    #
    # The SHAPE is still required, so this is a widening and not a removal: an
    # `<epic>-w<n>-<kebab>` slug, or a PR number. A bare word, a name, or "known
    # issue" still reds.
    for {payload, _arm, key, reason} <- @known_open do
      assert reason =~ ~r/[a-z][a-z0-9]*-w\d+-[a-z0-9-]+|PR #\d+/,
             "#{payload}/#{key}: a KNOWN OPEN row must name the task or PR that closes it"
    end

    # THE WIDENING IS NOT A HOLE. Prose that merely sounds like an owner is
    # still refused — proved by running the real predicate over strings that
    # have no slug and no PR number, rather than asserting it about itself.
    for not_a_tracker <- ["known issue", "tracked internally", "dr-w", "wave 54", "see the epic"] do
      refute not_a_tracker =~ ~r/[a-z][a-z0-9]*-w\d+-[a-z0-9-]+|PR #\d+/,
             "#{inspect(not_a_tracker)} is not a tracker and must not satisfy the rule"
    end

    reconciled = MapSet.new(@reconciled, fn {p, a, k, _} -> {p, a, k} end)
    open = MapSet.new(@known_open, fn {p, a, k, _} -> {p, a, k} end)
    assert MapSet.disjoint?(reconciled, open)

    # Today's divergence is NOT blessed wholesale as reconciled. If this ever
    # reads zero, the split has stopped meaning anything.
    assert length(@known_open) > 0
  end

  # Rows present in BOTH maps whose count moved in the direction `cmp` says,
  # carrying BOTH numbers: "which way and by how much" is the whole message.
  defp moved(before, now, cmp) do
    for {name, was} <- before,
        is = now[name],
        is != nil,
        cmp.(was, is),
        into: %{},
        do: {name, {was, is}}
  end

  defp fmt_sites(map) when map_size(map) == 0, do: "(none)"

  defp fmt_sites(map) do
    map
    |> Enum.sort()
    |> Enum.map_join(", ", fn
      {name, {was, is}} -> "#{name}: #{was} site(s) -> #{is}"
      {name, count} -> "#{name} x#{count}"
    end)
  end

  defp barkpark, do: Enum.find(@pairs, &(&1.name == "barkpark_json/6"))
  defp pressure, do: Enum.find(@pairs, &(&1.name == "barkpark_json/6 pressure"))
  defp site_deploy, do: Enum.find(@pairs, &(&1.name == "barkpark_json/6 site_deploy"))

  defp platform_delivery, do: Enum.find(@pairs, &(&1.name == "PlatformDelivery.to_json/1"))

  # Every struct in internal/cloudclient that declares `key` as a json tag. Used
  # only by the anti-vacuity test above, to show a name is claimed by more than
  # one struct — which is what makes the file-global union blind in the first
  # place.
  defp struct_owners(src, key) do
    ~r/^type (\w+) struct \{\n(.*?)\n\}$/ms
    |> Regex.scan(src, capture: :all_but_first)
    |> Enum.filter(fn [_name, body] -> key in Go.all_tags(body) end)
    |> Enum.map(fn [name, _body] -> name end)
  end

  defp fmt(set) do
    case Enum.sort(set) do
      [] -> "(none)"
      keys -> Enum.join(keys, ", ")
    end
  end
end

# =============================================================================
# THE WORKER-SEAM CALLER CENSUS — dr-w26-s4
# =============================================================================

defmodule BarkparkCloud.WorkerSeamCallerCensus do
  @moduledoc """
  Side C of the same wire: a write route the control plane SHIPS that nothing in
  this tree ever calls.

  The payload census above proves the two ends of a payload agree. It cannot see
  the failure one level up — a producer that merged, is correct, and is joined to
  NOTHING. `POST /v1/internal/platform-deliveries` has been live for two waves
  with zero callers: the recorder was never wired, so the table it writes stays
  empty, every read off it is honestly zero, and no test in this tree could tell
  that from "nothing was delivered".

  ## The corpus is POSITIVELY declared, and that is the whole ruling

  A SUBTRACTIVE corpus ("everything except router.ex, cloud/test and
  internal/cli") is vacuous here, measurably and on the day it lands:
  `c318eed604:tooling/grip/ledger/crown-writer-seam-live-2026-08-08.md` carries the crown's
  path twice, in curl RECIPES. Prose describing a route is not a caller. Under a
  subtractive corpus this arm would have scored the crown CALLED and shipped
  green — an instrument that certifies the exact hole it was built to find.

  So the corpus is a positive declaration: five `@roots`, an `@extensions`
  allowlist, and `@refused` by name. The `*.md` refusal is the LOAD-BEARING one
  — `tooling/**` alone is a no-op (no tooling file with an allowlisted extension
  carries the literal), and the suite asserts that rather than assuming it.

  `internal/cli/**` STAYS IN. `scripts/cloud-path-escape-check.sh` refuses to
  DISPATCH on it, and that is a CI-cost decision about which PRs pay for a
  Postgres-backed suite. Borrowing it as a decision about what counts as a caller
  is a category error: `internal/cli` is where `bp cloud` calls the worker seam,
  and a corpus that could not see it would report caller-less about routes that
  are called.

  ## The predicate, and what it cannot see

  Fixed string, never a regex: a route's literal PREFIX (up to its first
  `:param`) and its literal TAIL (after its last `:param`) must appear on the
  SAME LINE.

  A CALL-SHAPED predicate — one that also demands `curl` / `http.NewRequest` / a
  verb on that line — is REFUTED, not merely unused: measured on this tree it
  scores most of the 29 routes caller-less, because Go builds the path and issues the
  request on different lines. A predicate that reds 21 true positives is not
  stricter, it is broken.

  What it cannot see is a path assembled across lines or shell variables
  (`BASE="$CP/v1/internal"` … `"$BASE/platform-deliveries"`). That direction is
  SAFE — an unseen caller scores caller-less, i.e. a FALSE RED a human resolves
  by adding an allowlist row — and it is pinned as a unit test rather than left
  as a hope.
  """

  # Anchored on this file's own directory: cloud/test/barkpark_cloud → repo root.
  @default_repo_root Path.expand("../../..", __DIR__)

  # The five roots. `.github/workflows` and `deploy` are where a CI recorder
  # would live; `internal` and `scripts` are where the workers and the proof
  # scripts live; `cloud/lib` is the plane calling its own seam.
  @roots [".github/workflows", "cloud/lib", "deploy", "internal", "scripts"]

  # Positive extension allowlist. Anything else is not a caller: `.json`, `.txt`,
  # `.golden` and `.service` are data and fixtures, and `.md` is prose.
  @extensions ~w(.go .sh .ex .exs .yml .yaml .py .mjs)

  # Refused BY NAME, each for a measured reason:
  #   tooling/**   ledger prose; not under @roots today, so this is belt-and-braces
  #   *.md         prose. THE load-bearing refusal — see @moduledoc
  #   router.ex    the producer itself. All 29 routes self-hit >= 2 (the route
  #                line plus its own doc block), so including it scores 29/29 CALLED
  #   *_test.go    two Go tests carry a contiguous deprovision literal
  #   *_test.exs   the same shape on the Elixir side
  @refused ["tooling/**", "*.md", "router.ex", "*_test.go", "*_test.exs"]

  @doc "The five declared roots."
  def roots, do: @roots

  @doc "The declared extension allowlist."
  def extensions, do: @extensions

  @doc "The by-name refusals, as declared."
  def refused, do: @refused

  @doc """
  The repo root, or a raise. NEVER a clean tree: a wrong root would walk nothing,
  find no callers, and report all 29 routes caller-less — or, worse, parse no
  routes at all and report a perfectly clean census over an empty population.
  """
  def repo_root!(root \\ @default_repo_root) do
    sentinels = ["scripts/cloud-path-escape-check.sh", "cloud/lib/barkpark_cloud/web/router.ex"]
    missing = Enum.reject(sentinels, &File.regular?(Path.join(root, &1)))

    if missing != [] do
      raise "worker-seam caller census: #{root} is not this repo root " <>
              "(missing #{Enum.join(missing, ", ")})"
    end

    root
  end

  @doc """
  The caller corpus: repo-relative paths, sorted. `roots` / `exts` / `refusals`
  are parameters so the suite can MUTATE the declaration and prove each guard is
  load-bearing, rather than asserting that today's list is today's list.
  """
  def corpus(root, roots \\ @roots, exts \\ @extensions, refusals \\ @refused) do
    roots
    |> Enum.flat_map(&walk(Path.join(root, &1), root))
    |> Enum.filter(&(Path.extname(&1) in exts))
    |> Enum.reject(&refused?(&1, refusals))
    |> Enum.sort()
  end

  @doc "Corpus entries a refusal should have kept out. Empty, or the guard is gone."
  def prose_in_corpus(files) do
    Enum.filter(files, fn rel ->
      String.ends_with?(rel, ".md") or String.starts_with?(rel, "tooling/") or
        Path.basename(rel) == "router.ex" or String.ends_with?(rel, "_test.go") or
        String.ends_with?(rel, "_test.exs")
    end)
  end

  @doc "Every `/v1/internal/**` WRITE route in the router, as `{verb, path}`."
  def write_routes(router_path) do
    routes =
      router_path
      |> File.read!()
      |> String.split("\n")
      |> Enum.flat_map(fn line ->
        case Regex.run(~r/^\s*(post|put|patch|delete)\s+"(\/v1\/internal[^"]*)"\s+do\s*$/, line) do
          [_, verb, path] -> [{String.upcase(verb), path}]
          nil -> []
        end
      end)

    if routes == [] do
      raise "worker-seam caller census: no write routes parsed from #{router_path}"
    end

    routes
  end

  @doc "A route's fixed-string `{prefix, tail}`; both must land on ONE line."
  def split(path) do
    segs = String.split(path, "/")
    params = for {s, i} <- Enum.with_index(segs), String.starts_with?(s, ":"), do: i

    case params do
      [] ->
        {path, ""}

      _ ->
        prefix = segs |> Enum.take(List.first(params)) |> Enum.join("/") |> Kernel.<>("/")

        tail =
          case Enum.drop(segs, List.last(params) + 1) do
            [] -> ""
            rest -> "/" <> Enum.join(rest, "/")
          end

        {prefix, tail}
    end
  end

  @doc "Does ONE line call this route?"
  def line_calls?(line, {prefix, tail}) do
    String.contains?(line, prefix) and (tail == "" or String.contains?(line, tail))
  end

  # Every `/v1/internal/**` route's fixed prefix contains this (see callers/3).
  @internal_marker "/v1/internal"

  @doc """
  `%{route => [{file, line}, …]}` over the corpus. One pass per file, every route
  tested per line.
  """
  def callers(root, routes, files) do
    splits = Map.new(routes, fn r -> {r, split(elem(r, 1))} end)
    empty = Map.new(routes, &{&1, []})

    # THE MARKER PREFILTER (task-88a2b6297536e2fc). MUTATION D widens the corpus
    # to every `.md` in the tree, and scanning each line of each file against
    # all routes took ~50 s alone and past the 60 s ExUnit timeout on a loaded
    # runner. `line_calls?/2` needs the route's PREFIX on the line, and every
    # prefix `write_routes/1` can parse contains `@internal_marker`. So a file
    # or line without the marker can never match, and skipping it changes no
    # verdict. `marker_bounded?/1` checks that premise on the parsed splits
    # every call; if it ever fails, the full scan runs as before.
    marker = if marker_bounded?(Map.values(splits)), do: @internal_marker, else: ""

    Enum.reduce(files, empty, fn rel, acc ->
      # raw: see walk/2
      body = root |> Path.join(rel) |> read_raw!()

      if String.contains?(body, marker) do
        scan_lines(body, marker, routes, splits, rel, acc)
      else
        acc
      end
    end)
  end

  @doc "Does every route prefix contain the internal marker? (the prefilter's premise)"
  def marker_bounded?(splits),
    do:
      splits != [] and
        Enum.all?(splits, fn {prefix, _tail} -> String.contains?(prefix, @internal_marker) end)

  defp scan_lines(body, marker, routes, splits, rel, acc) do
    body
    |> String.split("\n")
    |> Enum.with_index(1)
    |> Enum.filter(fn {line, _n} -> String.contains?(line, marker) end)
    |> Enum.reduce(acc, fn {line, n}, acc ->
      Enum.reduce(routes, acc, fn route, acc ->
        if line_calls?(line, splits[route]),
          do: Map.update!(acc, route, &[{rel, n} | &1]),
          else: acc
      end)
    end)
  end

  @doc """
  A route's NAMESPACE — everything above its own last segment.

  `/v1/internal/platform-deliveries` -> `/v1/internal`. This is the conjunct
  `loose_mentions/3` takes a loose spelling against.
  """
  def namespace(path) do
    path |> String.split("/") |> Enum.drop(-1) |> Enum.join("/")
  end

  @doc """
  The LOOSE spellings of a route's own last segment: kebab (the URL spelling),
  spaced prose, UpperCamel and lowerCamel.
  """
  def loose_spellings(path) do
    seg = path |> String.split("/") |> List.last()
    upper = seg |> String.replace("-", "_") |> Macro.camelize()
    lower = String.downcase(String.at(upper, 0)) <> String.slice(upper, 1..-1//1)
    [seg, String.replace(seg, "-", " "), upper, lower]
  end

  @doc "The snake_case spelling of a route's own last segment — the Postgres table name."
  def snake_spelling(path) do
    path |> String.split("/") |> List.last() |> String.replace("-", "_")
  end

  @doc """
  Loose-spelling mentions of each route's own name in `bodies`, as
  `{file, spelling}`. `spellings` supplies the spellings per path, so the loose
  arm and the snake arm share ONE predicate.

  THE NAMESPACE CONJUNCT, and why it is not a loosening. A loose spelling on its
  own is not evidence of a caller. The last segment of
  `/v1/internal/platform-deliveries` camelizes to `PlatformDeliveries`, which is
  ALSO the Go client method for the unrelated READ route `GET /v1/deliveries`
  (internal/cloudclient/deliveries.go:164), and its snake spelling
  `platform_deliveries` is the Postgres table name. Both collide by substring
  containment of a camelized noun, not by calling anything: `grep -c "/v1/internal"`
  returns 0 in both colliding Go files. So a mention counts only when the SAME
  FILE also types the route's namespace somewhere. A genuine split-across-lines
  caller does type it — the trap shape pinned by "THE INTERPOLATION TRAP" is
  `BASE="$CP/v1/internal"` followed by `curl -X POST "$BASE/platform-deliveries"`,
  and its first line carries the namespace.

  THE HONEST NARROWING: a caller that splits the NAMESPACE ITSELF across lines
  escapes this arm and degrades to caller-less, which arm 1 covers with an
  allowlist row. This arm no longer claims "no mention in ANY spelling"; it
  claims "no mention in any spelling, by a file that also names the seam's
  namespace" — and the wider claim is exactly what fired on a non-caller.
  """
  def loose_mentions(routes, bodies, spellings) do
    for {_verb, path} <- routes,
        ns = namespace(path),
        {rel, body} <- bodies,
        String.contains?(body, ns),
        spelling <- spellings.(path),
        String.contains?(body, spelling),
        do: {rel, spelling}
  end

  @doc "The routes with zero callers in `files`, sorted."
  def caller_less(root, routes, files) do
    root
    |> callers(routes, files)
    |> Enum.filter(fn {_route, hits} -> hits == [] end)
    |> Enum.map(&elem(&1, 0))
    |> Enum.sort()
  end

  # RAW, NOT THROUGH THE FILE SERVER (task-78e0c72801843f0f). `File.read!/1`,
  # `File.regular?/1` and `File.dir?/1` are each a call into the node's ONE
  # `file_server_2`, which every async test in the suite shares. MUTATION D walks
  # a 2733-file corpus (all of tooling/ and every .md) three times — about 11k
  # file-server round trips per corpus — and on PR #21031's run it hit the 60 s
  # ExUnit timeout PARKED in `File.read!` -> `:file.call`, queued behind other
  # tests' file IO. Alone it takes ~1.4 s. A `:raw` stat or open runs in the
  # calling process and never queues there; only the ~261 `File.ls!/1` calls
  # (no raw form) still do. The bytes read and the files listed are identical.
  defp walk(path, root) do
    cond do
      File.regular?(path, [:raw]) ->
        [Path.relative_to(path, root)]

      File.dir?(path, [:raw]) ->
        path |> File.ls!() |> Enum.flat_map(&walk(Path.join(path, &1), root))

      true ->
        []
    end
  end

  defp read_raw!(path) do
    {:ok, fd} = :file.open(path, [:read, :raw, :binary])

    try do
      read_all(fd, [])
    after
      :file.close(fd)
    end
  end

  defp read_all(fd, acc) do
    case :file.read(fd, 1_048_576) do
      {:ok, chunk} -> read_all(fd, [acc | chunk])
      :eof -> IO.iodata_to_binary(acc)
      {:error, reason} -> raise File.Error, reason: reason, action: "read file", path: "(raw fd)"
    end
  end

  defp refused?(rel, refusals) do
    base = Path.basename(rel)

    Enum.any?(refusals, fn
      "tooling/**" -> String.starts_with?(rel, "tooling/")
      "*" <> suffix -> String.ends_with?(base, suffix)
      exact -> base == exact
    end)
  end
end

defmodule BarkparkCloud.WorkerSeamCallerCensusTest do
  @moduledoc """
  Four arms, each able to lose:

    1. NO NEW CALLER-LESS ROUTE — a write route shipped without a caller reds.
    2. THE ALLOWLIST CANNOT ROT — a route that GAINED a caller reds, forcing the
       row to be deleted. Without this the allowlist becomes a graveyard and arm
       1 quietly stops covering every route in it.
    3. THE CORPUS IS DECLARED — a floor on its size (a walk that silently
       stopped recursing would otherwise report a clean tree) and an explicit
       "prose entered the corpus" guard.
    4. THE PREDICATE IS NOT THE PRODUCER — all 29 routes self-hit router.ex at
       least twice, so including the producer would score them all called; and
       the crown's LOOSE spellings are absent from the corpus, so its caller-less
       verdict is not an artefact of predicate strictness.

  Plus the SELF-DECLARATION: `cloud-path-escape-check.sh` is structurally blind
  to this arm's reads, so the arm asserts its own dispatch coverage.
  """

  use ExUnit.Case, async: true

  alias BarkparkCloud.WorkerSeamCallerCensus, as: Seam

  @router Path.expand("../../lib/barkpark_cloud/web/router.ex", __DIR__)
  @escape_check "scripts/cloud-path-escape-check.sh"

  # Measured 2026-08-09: 634 files. The floor is a LOWER BOUND on the walk's
  # liveness, not a headcount — a `File.ls!` that stopped recursing would report
  # every route caller-less, which is at least loud; a filter that swallowed the
  # corpus entirely would report a clean tree, which is not.
  @corpus_floor 550

  # RULED: write routes that ship with no caller in this tree. One row, one
  # reason, and arm 2 deletes it the moment the route gains a caller.
  #
  # EMPTY, and that is the point. dr-w26-s4's single row ruled
  # `POST /v1/internal/platform-deliveries` — the crown's writer seam, merged and
  # correct for two waves and wired to nothing. dr-w26-s5 landed the recorder in
  # `.github/workflows/deploy.yml`, so arm 2 (the anti-rot arm) would RED on the
  # stale row: the route now has a caller. The row is deleted here rather than
  # kept, which is exactly the lifecycle the arm exists to force.
  @caller_less_allowlist []

  setup_all do
    root = Seam.repo_root!()
    files = Seam.corpus(root)
    routes = Seam.write_routes(@router)

    {:ok,
     root: root, files: files, routes: routes, caller_less: Seam.caller_less(root, routes, files)}
  end

  # ---------------------------------------------------------------------------
  # arm 1 — a write route with no caller
  # ---------------------------------------------------------------------------

  test "NO NEW CALLER-LESS ROUTE: every /v1/internal write route is called, or ruled", ctx do
    allowlisted = MapSet.new(@caller_less_allowlist, &elem(&1, 0))
    new = MapSet.difference(MapSet.new(ctx.caller_less), allowlisted)

    assert MapSet.equal?(new, MapSet.new()), """
    write route(s) shipped with NO caller anywhere in the declared corpus
    (#{length(ctx.files)} files over #{Enum.join(Seam.roots(), ", ")}):

    #{fmt_routes(new)}

    A route nothing calls is a producer joined to nothing: it is correct, it is
    merged, and the table behind it stays empty forever. Wire a caller, or add a
    row to @caller_less_allowlist naming WHY it ships unwired and what closes it.
    """
  end

  # ---------------------------------------------------------------------------
  # arm 2 — the allowlist cannot rot
  # ---------------------------------------------------------------------------

  test "THE ALLOWLIST CANNOT ROT: a ruled route that gained a caller reds", ctx do
    allowlisted = MapSet.new(@caller_less_allowlist, &elem(&1, 0))
    stale = MapSet.difference(allowlisted, MapSet.new(ctx.caller_less))

    assert MapSet.equal?(stale, MapSet.new()), """
    allowlisted route(s) now HAVE a caller — delete its allowlist row:

    #{fmt_routes(stale)}

    Keeping the row is how an allowlist becomes a graveyard: arm 1 stops covering
    these routes, and a LATER caller-less regression on the same route ships
    green.
    """

    for {route, reason} <- @caller_less_allowlist do
      assert route in ctx.routes, "#{inspect(route)}: not a write route in #{@router}"
      assert byte_size(reason) > 40, "#{inspect(route)}: a reason this short is not a ruling"

      assert reason =~ ~r/dr-w\d+-[a-z0-9-]+|PR #\d+/,
             "#{inspect(route)}: a ruled row must name the task or PR that closes it"
    end
  end

  # ---------------------------------------------------------------------------
  # arm 3 — the corpus is DECLARED, and prose stays out of it
  # ---------------------------------------------------------------------------

  test "THE CORPUS IS DECLARED: five roots, an extension allowlist, and no prose", ctx do
    # MEASURED first, PINNED second. The order is load-bearing: if the literal
    # pins ran first, every mutation of the declaration would red on "the list is
    # not the list" and the guards below would never be REACHED — which is how a
    # guard quietly stops being provable by mutation.
    assert length(ctx.files) >= @corpus_floor,
           "the corpus walk collapsed to #{length(ctx.files)} files (floor #{@corpus_floor}) — " <>
             "a shrunken corpus reports caller-less about routes that ARE called"

    prose = Seam.prose_in_corpus(ctx.files)

    assert prose == [],
           "prose entered the corpus: #{length(prose)} entries, e.g. " <>
             "#{inspect(Enum.take(prose, 5))}. A file that DESCRIBES a route is not a caller — " <>
             "one curl recipe in a ledger is enough to score this whole census green."

    for rel <- ctx.files do
      assert Path.extname(rel) in Seam.extensions(), "#{rel}: outside the extension allowlist"
    end

    assert Seam.roots() == [".github/workflows", "cloud/lib", "deploy", "internal", "scripts"]
    assert Seam.extensions() == ~w(.go .sh .ex .exs .yml .yaml .py .mjs)
    assert Seam.refused() == ["tooling/**", "*.md", "router.ex", "*_test.go", "*_test.exs"]

    # internal/cli STAYS IN. The dispatcher's refusal to RUN on it is a CI-cost
    # decision; borrowing it as a ruling about what counts as a caller would make
    # the corpus lie, because internal/cli is where `bp cloud` calls the seam.
    assert Enum.any?(ctx.files, &String.starts_with?(&1, "internal/cli/"))
  end

  # task-88a2b6297536e2fc: the marker prefilter in `callers/3` is only exact
  # while every parsed route prefix carries `/v1/internal`. Pin the premise on
  # the live router, and pin that a route outside it turns the prefilter off.
  test "THE PREFILTER'S PREMISE holds on the live router, and a foreign prefix disarms it", ctx do
    splits = Enum.map(ctx.routes, fn {_verb, path} -> Seam.split(path) end)
    assert Seam.marker_bounded?(splits)
    refute Seam.marker_bounded?([{"/v1/elsewhere/", ""} | splits])
  end

  test "MUTATION D: prose is refused TWICE, and the *.md refusal is the load-bearing one", ctx do
    # tooling/ ALONE is a no-op: no tooling file with an allowlisted extension
    # carries a route literal, so the verdict does not move.
    with_tooling = Seam.corpus(ctx.root, Seam.roots() ++ ["tooling"])
    assert Seam.caller_less(ctx.root, ctx.routes, with_tooling) == ctx.caller_less

    # Dropping ONLY the extension allowlist still keeps prose out — the by-name
    # refusal is the second layer.
    ext_only = Seam.corpus(ctx.root, Seam.roots() ++ ["tooling"], Seam.extensions() ++ [".md"])
    assert Seam.prose_in_corpus(ext_only) == []

    # Dropping BOTH is D441's subtractive corpus, and it is VACUOUS: the crown
    # scores CALLED off ledger prose that describes it in a curl recipe.
    vacuous =
      Seam.corpus(
        ctx.root,
        Seam.roots() ++ ["tooling"],
        Seam.extensions() ++ [".md"],
        Seam.refused() -- ["*.md", "tooling/**"]
      )

    offenders = Seam.prose_in_corpus(vacuous)
    assert offenders != [], "the prose guard cannot fire — it is not a guard"
    assert Enum.any?(offenders, &String.ends_with?(&1, ".md"))

    assert Seam.caller_less(ctx.root, ctx.routes, vacuous) == [],
           "prose in the corpus is supposed to LAUNDER the crown into 'called' — if it no " <>
             "longer does, this mutation has stopped reproducing the vacuity it pins"
  end

  test "FAIL CLOSED: a wrong repo root RAISES rather than reporting a clean tree" do
    assert_raise RuntimeError, ~r/is not this repo root/, fn ->
      Seam.repo_root!(Path.join(System.tmp_dir!(), "definitely-not-the-barkpark-repo"))
    end

    assert_raise RuntimeError, ~r/no write routes parsed/, fn ->
      Seam.write_routes(Path.expand("../../mix.exs", __DIR__))
    end
  end

  # ---------------------------------------------------------------------------
  # arm 4 — the predicate is not the producer, and not merely strict
  # ---------------------------------------------------------------------------

  test "THE PRODUCER SELF-HITS: every one of the 29 routes hits router.ex >= 2 times", ctx do
    lines = @router |> File.read!() |> String.split("\n")

    self_hits =
      Map.new(ctx.routes, fn route ->
        s = Seam.split(elem(route, 1))
        {route, Enum.count(lines, &Seam.line_calls?(&1, s))}
      end)

    assert map_size(self_hits) == 29, "expected 29 write routes, saw #{map_size(self_hits)}"

    {min_route, min_hits} = Enum.min_by(self_hits, &elem(&1, 1))

    assert min_hits >= 2,
           "#{inspect(min_route)} self-hits router.ex only #{min_hits}x — the by-name refusal " <>
             "of router.ex is justified by the MINIMUM over all 23, never by a sample"

    # LOOSE spellings of every CALLER-LESS route's own segment: zero in the
    # corpus. That is what rules out the alternative explanation for arm 1's
    # verdict — that the route IS called and the fixed-string predicate is simply
    # too strict to see it. Nothing in the corpus mentions the seam at all, in
    # any spelling, so strictness is not what made it caller-less.
    #
    # Scoped to the caller-less set on purpose, so it RETIRES itself: the moment
    # a recorder lands, the route leaves this set and the assertion stops asking.
    # Pinning the crown's spellings literally would have turned this into a
    # permanent red on the very PR that fixes the hole.
    bodies = Map.new(ctx.files, &{&1, File.read!(Path.join(ctx.root, &1))})

    loose_hits = Seam.loose_mentions(ctx.caller_less, bodies, &Seam.loose_spellings/1)

    assert loose_hits == [], """
    a caller-less route's name appears in the corpus in a LOOSE spelling, in a
    file that ALSO names the route's namespace:
    #{inspect(loose_hits)}

    Either that IS a caller the fixed-string predicate could not see (split
    across lines — fix the caller to build the path as one literal), or the
    mention is prose that does not belong in a caller root.
    """

    # The snake_case spelling is the Postgres table name the PRODUCER uses, so
    # asserting zero on it tree-wide would measure the producer rather than a
    # caller. It is asserted zero OUTSIDE cloud/lib — where a caller would live.
    outside_producer =
      Enum.reject(bodies, fn {rel, _} -> String.starts_with?(rel, "cloud/lib/") end)

    # The SAME namespace conjunct. Repairing the loose arm alone leaves this one
    # red on the identical collision, `platform_deliveries` in the two Go files.
    snake = Seam.loose_mentions(ctx.caller_less, outside_producer, &[Seam.snake_spelling(&1)])

    assert snake == [],
           "a caller-less seam's snake_case name is outside the producer: #{inspect(snake)}"
  end

  test "THE NAMESPACE CONJUNCT can lose: the spelling alone is not a mention", ctx do
    route = {:post, "/v1/internal/platform-deliveries"}
    assert Seam.namespace("/v1/internal/platform-deliveries") == "/v1/internal"
    assert Seam.snake_spelling("/v1/internal/platform-deliveries") == "platform_deliveries"
    assert "PlatformDeliveries" in Seam.loose_spellings("/v1/internal/platform-deliveries")

    # the collider: the camelized noun, no namespace anywhere in the file
    collider = [{"internal/cloudclient/deliveries.go", ~s|func (c *Client) PlatformDeliveries()|}]
    assert Seam.loose_mentions([route], collider, &Seam.loose_spellings/1) == []

    # the caller: same noun, and the namespace typed on the LINE ABOVE
    caller = [
      {"scripts/x.sh", ~s|BASE="$CP/v1/internal"\ncurl -X POST "$BASE/platform-deliveries"|}
    ]

    assert [{"scripts/x.sh", _} | _] =
             Seam.loose_mentions([route], caller, &Seam.loose_spellings/1)

    # and the real corpus is clean under it, which is what arm 4 asserts.
    #
    # This line used to read `assert ctx.caller_less != []`, pinning a NON-EMPTY
    # caller-less population. dr-w26-s5 emptied that population by wiring the
    # recorder, so the pin would have RED on the very PR that fixed the hole —
    # the same self-defeating shape arm 4's own loose-spelling assertion avoids
    # by scoping itself to the caller-less set. What this arm actually needs is
    # the POSITIVE fact, which is still able to lose: the crown is CALLED, by one
    # contiguous literal on one line of .github/workflows/deploy.yml. Delete the
    # recorder's POST, or split its path across lines, and this reds.
    refute {"POST", "/v1/internal/platform-deliveries"} in ctx.caller_less,
           "the crown is caller-less again — deploy.yml's record-delivery job lost its POST, " <>
             "or the route path stopped being one contiguous literal on one line"
  end

  test "THE INTERPOLATION TRAP: a path split across shell variables scores caller-less" do
    s = Seam.split("/v1/internal/platform-deliveries")

    # positive control — one contiguous literal on one line IS a caller
    assert Seam.line_calls?(~s|curl -X POST "$CP/v1/internal/platform-deliveries"|, s)

    # the trap: the same recorder, assembled across two lines. NOT seen.
    refute Seam.line_calls?(~s|BASE="$CP/v1/internal"|, s)
    refute Seam.line_calls?(~s|curl -X POST "$BASE/platform-deliveries"|, s)

    # The direction is SAFE: an unseen caller scores CALLER-LESS (a false red a
    # human resolves with an allowlist row), never CALLED. This is the honest
    # bound of a fixed-string predicate, pinned rather than hoped for.
  end

  # ---------------------------------------------------------------------------
  # SELF-DECLARATION — the corpus declares itself into the dispatcher
  # ---------------------------------------------------------------------------

  test "SELF-DECLARATION: every root this arm walks is declared in CLOUD_PATHS", ctx do
    body = ctx.root |> Path.join(@escape_check) |> File.read!()
    [_, block] = Regex.run(~r/\nCLOUD_PATHS='([^']*)'/, body)
    declared = block |> String.split("\n") |> Enum.reject(&(&1 == ""))

    assert length(declared) >= 10, "CLOUD_PATHS collapsed to #{length(declared)} entries"

    # cloud-path-escape-check.sh resolves `"../…"` literals out of cloud/lib and
    # cloud/test. This arm has none that escape — it computes a repo root ONCE
    # and joins plain relative names onto it — so the ratchet is structurally
    # blind to every file it reads: it reported the same 10 repo-root reads
    # before this arm existed and after it walked 634 files. The declaration is
    # therefore VOLUNTARY, and a voluntary declaration nothing asserts is a
    # comment. This is the assertion that makes it able to lose.
    for root <- Seam.roots() do
      assert Enum.any?(declared, &(&1 == root or String.starts_with?(&1, root <> "/"))),
             "root #{root} is walked by this arm but nothing in CLOUD_PATHS covers it — " <>
               "a PR editing it would SKIP the Cloud gate that runs this census"
    end

    # The four entries dr-w26-s4 added, by name — the workflow one now as the
    # DIRECTORY it became. `.github/workflows/deploy.yml` is the entry that
    # mattered most: before it, a deploy.yml-only PR dispatched NOTHING in this
    # set, so the recorder could land — or vanish — with no code gate at all. It
    # was folded into `.github/workflows/**` by
    # dr-w26-s4-followup-widen-escape-harness, because this arm walks the WHOLE
    # `.github/workflows` directory and an exact-file pin rots the moment a
    # caller moves one file over. The glob is strictly stronger here: it still
    # covers deploy.yml, and it also covers the next workflow the corpus reads.
    for entry <- ["cloud/lib/**", "deploy/**", "internal/**", ".github/workflows/**"] do
      assert entry in declared, "CLOUD_PATHS lost #{entry} — dr-w26-s4's declaration"
    end

    # …and the ruling the fold must not have thrown away: whatever shape the
    # entry takes, a deploy.yml-only PR still dispatches this suite.
    assert Enum.any?(
             declared,
             &(&1 == ".github/workflows/deploy.yml" or &1 == ".github/workflows/**")
           ),
           "nothing in CLOUD_PATHS dispatches on .github/workflows/deploy.yml — the recorder " <>
             "seam this arm scores can land, or vanish, with no code gate at all"
  end

  defp fmt_routes(set) do
    case Enum.sort(set) do
      [] -> "(none)"
      rs -> Enum.map_join(rs, "\n", fn {verb, path} -> "  #{verb} #{path}" end)
    end
  end
end

defmodule BarkparkCloud.EvaluatedCensusKeySetTest do
  @moduledoc """
  THE HELPER-NESTED EMIT, CENSUSED (dr-w32-bl-census-helper-emit-escapes-both-gates).

  ## The hole this closes

  Every key census above this one reads the SOURCE. `Extract.payload/3` walks a
  clause's result expression and collects literal map keys — top level, plus a
  value that is itself a map LITERAL. A value that is a CALL contributes
  nothing, by design: the moduledoc explains that following every local call
  over-collects private shapes and turns the allowlist into a junk drawer.

  The price of that bound is measured, not assumed. `census/3`'s payload hands
  seven of its keys to named private helpers, and every key those helpers write
  is invisible to the AST census. Wave 32 proved it by mutation: a probe key
  added to `census/3`'s own top-level map reds `payload_key_set_census_test.exs`
  on two arms, and the IDENTICAL key added one level down inside `class_rows/3`
  — which really does reach the wire under `classes[]` — leaves BOTH censuses
  green.

  ## What this module does instead

  It does not read the source at all. It EVALUATES `census/3` against a fixture
  built to make every branch of the payload non-empty, walks the returned term
  to its leaves, and compares the resulting set of key PATHS against
  `@emitted_paths`. A path is `classes[].agency` — the `[]` marks a list, so a
  key added inside a per-row producer is a new path and reds by name.

  Two evaluations, UNIONED: a rich window (a deferral population above
  `min_sample`, so `deferral_wait` names its quantiles) and a thin one (below
  it, so the refusal arms run). `refused/2` writes the same three keys either
  way, so the union is small — but a future refusal that grows a key would
  otherwise be visible on one arm only.

  ## Why an exact set and not a floor

  A floor counts. This NAMES. `@emitted_paths` is compared both directions:
  a key that appears without its row reds as UNREGISTERED (the wave-32 probe),
  and a key that disappears reds as MISSING (a wire shape silently dropped).
  Neither direction is a count, so neither can be satisfied by an accident of
  arithmetic elsewhere in the payload.

  ## The positive control

  A walk that returns nothing agrees with an empty register. So
  `@helper_produced` names, per helper, one path that ONLY that helper can
  produce, and the walk must contain every one of them. A zero here is a broken
  walk, never a clean payload.
  """
  use BarkparkCloud.DataCase, async: false

  alias BarkparkCloud.{Accounts, DeployLedger, Registry, Repo}
  alias BarkparkCloud.Registry.Deployment

  @password "correct-horse-battery"

  # PINNED, and wholly on the LATE side of the `deferred` vocabulary boundary
  # (2026-08-05): a straddling window makes `census/3` refuse its rates, and a
  # refusal rewrites values in place rather than adding keys — but pinning the
  # window keeps this fixture's payload the same shape on every run regardless.
  @from ~U[2026-08-06 00:00:00Z]
  @to ~U[2026-08-10 00:00:00Z]

  # Verbatim corpus samples, same provenance as DeployLedgerTest's.
  @r409_coded "the instance refused the deploy (HTTP 409): already_running — a deploy is already in flight"
  @r500 "the instance refused the deploy (HTTP 500)"
  @gh_push "github push builds require a linked GitHub repo on this site — link a repo to this site, or deploy an artifact via bp deploy"

  # ── SIDE A: the register, one row per key PATH the wire carries ──────────
  #
  # `a.b` is a nested map, `a[].b` a key on every row of a list. Compared in
  # BOTH directions, so this is a NAME check and never a count: a key that
  # appears without a row reds UNREGISTERED (the wave-32 probe), and a key that
  # stops appearing reds MISSING (a wire shape dropped in silence).
  #
  # Derived, not retyped: every entry below was printed by this module's own
  # walk over a real `census/3` return, never transcribed from the source.
  @emitted_paths [
    "abandoned",
    "abandoned_basis",
    "abandoned_unreadable",
    "boundaries",
    "boundaries[].instant",
    "boundaries[].method",
    "boundaries[].source",
    "boundaries[].subject",
    "boundaries[].voids",
    # dr-w22-s5. The box door's OWN denominator, keyed on the capacity-409 prose
    # marker across ALL statuses rather than on `deferral_cause` — a column
    # written in exactly one code path, so a capacity refusal that settled
    # `failed` carries a NULL cause and no cause-keyed reader can see it. Every
    # path here is decoded by `cloudclient.DeployBoxDoor` in the same commit.
    # `by_status[]`'s own two keys (`status`, `count`) are NOT registered: the
    # evaluated payload this census walks carries an EMPTY list for it, so those
    # paths are not on this wire to be named. They ride `DeployBoxDoorStatus`.
    "box_door",
    "box_door.basis",
    "box_door.by_status",
    "box_door.cause_keyed",
    "box_door.cause_predicate",
    "box_door.predicate",
    "box_door.refusals",
    "box_door.unkeyed",
    "cancelled",
    "classes",
    "classes[].agency",
    "classes[].class",
    "classes[].count",
    "classes[].label",
    "classes[].share",
    "classes[].share.basis",
    "classes[].share.min_sample",
    "classes[].share.numerator",
    "classes[].share.pct",
    "classes[].share.reason",
    "classes[].share.refused",
    "classes[].share.sample",
    "coalesced_attempts",
    "coalesced_attempts.basis",
    "coalesced_attempts.reason",
    "coalesced_attempts.refused",
    "coalesced_attempts.since",
    "coalesced_attempts.value",
    "completeness",
    "completeness.accounted",
    "completeness.audited",
    "completeness.balanced",
    "completeness.method",
    "completeness.reason",
    "completeness.unaccounted",
    "coverage_cohorts",
    "coverage_cohorts.as_of",
    "coverage_cohorts.basis",
    "coverage_cohorts.clock",
    "coverage_cohorts.cohorts",
    "coverage_cohorts.cohorts[].cohort",
    "coverage_cohorts.cohorts[].covered",
    "coverage_cohorts.cohorts[].matured",
    "coverage_cohorts.cohorts[].never_covered",
    "coverage_cohorts.cohorts[].never_covered_by_environment",
    "coverage_cohorts.cohorts[].never_covered_by_environment[].environment",
    "coverage_cohorts.cohorts[].never_covered_by_environment[].never_covered",
    "coverage_cohorts.cohorts[].oldest_pending_seconds",
    "coverage_cohorts.cohorts[].pending",
    "coverage_cohorts.cohorts[].population",
    "coverage_cohorts.cohorts[].status",
    "coverage_cohorts.cohorts[].too_young",
    "coverage_cohorts.cohorts[].unreadable",
    "coverage_cohorts.covering_bound",
    "coverage_cohorts.maturity_seconds",
    "coverage_cohorts.never_covered_sites",
    "coverage_cohorts.never_covered_sites[].environment",
    "coverage_cohorts.never_covered_sites[].name",
    "coverage_cohorts.never_covered_sites[].never_covered",
    "coverage_cohorts.never_covered_sites[].site_id",
    "coverage_cohorts.never_covered_sites[].slug",
    "coverage_cohorts.never_covered_sites_total",
    "coverage_cohorts.never_covered_sites_truncated",
    "deferral_wait",
    "deferral_wait.as_of",
    "deferral_wait.basis",
    "deferral_wait.clock",
    "deferral_wait.covering_bound",
    "deferral_wait.max",
    "deferral_wait.max.basis",
    "deferral_wait.max.headroom",
    "deferral_wait.max.label",
    "deferral_wait.max.min_sample",
    "deferral_wait.max.quantile",
    "deferral_wait.max.reason",
    "deferral_wait.max.refused",
    "deferral_wait.max.sample",
    "deferral_wait.max.seconds",
    "deferral_wait.max.unresolved",
    "deferral_wait.max.unresolved_fraction",
    "deferral_wait.min_sample",
    "deferral_wait.oldest_pending_seconds",
    "deferral_wait.outcomes",
    "deferral_wait.outcomes[].count",
    "deferral_wait.outcomes[].label",
    "deferral_wait.outcomes[].outcome",
    "deferral_wait.p50",
    "deferral_wait.p50.basis",
    "deferral_wait.p50.headroom",
    "deferral_wait.p50.label",
    "deferral_wait.p50.min_sample",
    "deferral_wait.p50.quantile",
    "deferral_wait.p50.reason",
    "deferral_wait.p50.refused",
    "deferral_wait.p50.sample",
    "deferral_wait.p50.seconds",
    "deferral_wait.p50.unresolved",
    "deferral_wait.p50.unresolved_fraction",
    "deferral_wait.p95",
    "deferral_wait.p95.basis",
    "deferral_wait.p95.headroom",
    "deferral_wait.p95.label",
    "deferral_wait.p95.min_sample",
    "deferral_wait.p95.quantile",
    "deferral_wait.p95.reason",
    "deferral_wait.p95.refused",
    "deferral_wait.p95.sample",
    "deferral_wait.p95.seconds",
    "deferral_wait.p95.unresolved",
    "deferral_wait.p95.unresolved_fraction",
    "deferral_wait.population",
    "deferral_wait.population.covered",
    "deferral_wait.population.deferred",
    "deferral_wait.population.pending",
    "deferral_wait.population.unreadable",
    "deferral_wait.sample",
    "deferral_wait.unresolved",
    "deferred",
    "deferred[].agency",
    "deferred[].class",
    "deferred[].count",
    "deferred[].label",
    "deferred[].share",
    "deferred[].share.basis",
    "deferred[].share.min_sample",
    "deferred[].share.numerator",
    "deferred[].share.pct",
    "deferred[].share.reason",
    "deferred[].share.refused",
    "deferred[].share.sample",
    "deferred_total",
    "failed",
    "failure_rate",
    "failure_rate.basis",
    "failure_rate.min_sample",
    "failure_rate.numerator",
    "failure_rate.pct",
    "failure_rate.reason",
    "failure_rate.refused",
    "failure_rate.sample",
    "in_flight",
    "live",
    "live_rate",
    "live_rate.basis",
    "live_rate.min_sample",
    "live_rate.numerator",
    "live_rate.pct",
    "live_rate.reason",
    "live_rate.refused",
    "live_rate.sample",
    "min_sample",
    "not_attempted",
    "not_attempted[].agency",
    "not_attempted[].class",
    "not_attempted[].count",
    "not_attempted[].label",
    "not_attempted[].share",
    "not_attempted[].share.basis",
    "not_attempted[].share.min_sample",
    "not_attempted[].share.numerator",
    "not_attempted[].share.pct",
    "not_attempted[].share.reason",
    "not_attempted[].share.refused",
    "not_attempted[].share.sample",
    "residual",
    "sites",
    "sites[].deferred",
    "sites[].failed",
    "sites[].failure_rate",
    "sites[].failure_rate.basis",
    "sites[].failure_rate.min_sample",
    "sites[].failure_rate.numerator",
    "sites[].failure_rate.pct",
    "sites[].failure_rate.reason",
    "sites[].failure_rate.refused",
    "sites[].failure_rate.sample",
    "sites[].live",
    "sites[].live_rate",
    "sites[].live_rate.basis",
    "sites[].live_rate.min_sample",
    "sites[].live_rate.numerator",
    "sites[].live_rate.pct",
    "sites[].live_rate.reason",
    "sites[].live_rate.refused",
    "sites[].live_rate.sample",
    "sites[].site_id",
    "sites[].terminal_failure_rate",
    "sites[].terminal_failure_rate.basis",
    "sites[].terminal_failure_rate.min_sample",
    "sites[].terminal_failure_rate.numerator",
    "sites[].terminal_failure_rate.pct",
    "sites[].terminal_failure_rate.reason",
    "sites[].terminal_failure_rate.refused",
    "sites[].terminal_failure_rate.sample",
    "sites[].top_class",
    "sites[].volume",
    "terminal_failure_rate",
    "terminal_failure_rate.basis",
    "terminal_failure_rate.min_sample",
    "terminal_failure_rate.numerator",
    "terminal_failure_rate.pct",
    "terminal_failure_rate.reason",
    "terminal_failure_rate.refused",
    "terminal_failure_rate.sample",
    "total_sites",
    "truncated",
    # dr-w16-s3-followup-class-vocabulary-unreachable. The class ENUM, as
    # against `classes[]` above, which is what the WINDOW observed. Its three
    # values are LISTS OF STRINGS, so the walk records the node and its three
    # keys and NOTHING below them — a class name is data, not a wire key, and
    # adding a class must not red a key-set register. Decoded by
    # `cloudclient.DeployVocabulary` in the same commit.
    "vocabulary",
    "vocabulary.classes",
    "vocabulary.deferred_classes",
    "vocabulary.not_attempted_classes",
    "volume",
    "window",
    "window.from",
    "window.to"
  ]

  # ── The positive control ─────────────────────────────────────────────────
  #
  # A walk that returns nothing agrees with an empty register, and a register
  # compared against nothing is the vacuous green this file exists to refuse.
  # So: one path per private helper whose map reaches the wire, each chosen so
  # that NO other producer in the payload writes it. A blind walk loses these
  # together, and the control reds before the register can go quiet.
  #
  # THIS LIST IS THE c0 ENUMERATION. Thirteen producers reach `census/3`'s wire;
  # twelve of them write at least one key of their own (`site_rows/1` writes
  # none — it delegates every key to `site_row/2` — and `top_class/1` returns a
  # scalar, so neither can be named here), and `refuse_across_boundary/2`,
  # `refuse_class_rows/2` and `straddled_boundary/2` rewrite values in place
  # without ever adding a name.
  @helper_produced [
    {"class_rows/3", "classes[].agency"},
    {"rate_basis/3 → rate/2", "failure_rate.numerator"},
    {"site_row/2", "sites[].top_class"},
    {"coalesced_attempts/2", "coalesced_attempts.since"},
    {"deferral_wait/2", "deferral_wait.outcomes[].outcome"},
    {"deferral_wait_quantile/5", "deferral_wait.p95.headroom"},
    {"coverage_cohorts/2", "coverage_cohorts.covering_bound"},
    {"coverage_cohort/2", "coverage_cohorts.cohorts[].too_young"},
    {"never_covered_by_environment/1",
     "coverage_cohorts.cohorts[].never_covered_by_environment[].environment"},
    {"coverage_site_row/1", "coverage_cohorts.never_covered_sites[].slug"},
    {"completeness/3", "completeness.unaccounted"},
    {"vocabulary/0", "vocabulary.classes"}
  ]

  # ── c0: how much of the wire the AST census cannot see ───────────────────
  #
  # The AST census above binds a Go decoder to a PATH through four pairs:
  # `census/3` (top level), its `window` nested literal, `site_row/2`
  # (`sites[]`) and `coverage_site_row/1`
  # (`coverage_cohorts.never_covered_sites[]`). Every other path on the wire is
  # written by a helper it does not follow.
  #
  # `DeployLedger.rate/2` is a fifth pair and is deliberately NOT credited here:
  # it censuses the rate node's key set as a free-standing SHAPE, bound to no
  # path, so it cannot tell `failure_rate` from `classes[].share` and a key
  # added to one of them but not the other is invisible to it either way.
  #
  # PINNED, and the direction of travel is DOWN. Narrow the AST census's blind
  # spot and this number falls; it must never rise without a reason written
  # beside it.
  # 161 -> 168 (dr-w22-s5): `box_door/1` is a private helper, so the AST census
  # sees only the top-level `box_door` key its call site writes and is blind to
  # all SEVEN of the node's inner paths. UP, and the reason is the same shape
  # dr-w32 filed — a helper writing to the wire — which is exactly why the
  # EVALUATED census above exists and names all eight.
  # 168 -> 171 (dr-w16-s3-followup-class-vocabulary-unreachable): `vocabulary/0`
  # is a private helper, so the AST census sees only the top-level `vocabulary`
  # key its call site writes and is blind to all THREE of the node's inner
  # paths. UP, and the reason is the same shape as `box_door/1` above — a helper
  # writing to the wire — which is why the EVALUATED census names all four.
  # 171 -> 172 (the deferral-wait node inherits the open right edge and now says
  # so): `deferral_wait/2` is a private helper, so the AST census sees only the
  # top-level `deferral_wait` key its call site writes and is blind to the
  # `covering_bound` path added inside it. UP by one, same shape as `box_door/1`
  # and `vocabulary/0` above — a helper writing to the wire — and the EVALUATED
  # census names it.
  # 172 -> 179 (dr-w16-bl-live-per-attempt-reaches-the-site-owner): `site_row/2`
  # gains `live_rate`, and `rate_basis/3` is a private helper — so the AST census
  # sees the top-level `sites[].live_rate` key the call site writes and is blind
  # to all SEVEN of the rate node's inner paths (`basis`, `min_sample`,
  # `numerator`, `pct`, `reason`, `refused`, `sample`). UP by seven, and the
  # reason is the one already standing beside `sites[].failure_rate.*` and
  # `sites[].terminal_failure_rate.*`, whose inner paths this census has never
  # been able to see either. The EVALUATED census above names all eight.
  @ast_blind_paths 179

  @ledger Path.expand("../../lib/barkpark_cloud/deploy_ledger.ex", __DIR__)

  alias BarkparkCloud.PayloadKeySetCensus.Extract

  defp user_fixture do
    {:ok, user} =
      Accounts.register_user(%{
        email: "u-#{System.unique_integer([:positive])}@example.com",
        password: @password
      })

    user
  end

  defp site_fixture do
    user = user_fixture()
    n = System.unique_integer([:positive])
    {:ok, team} = Accounts.create_team(%{name: "T #{n}", slug: "t-#{n}"})
    {:ok, _} = Accounts.add_member(team, user, "owner")
    {:ok, bp} = Registry.register_barkpark(team, %{name: "BP #{n}", slug: "bp-#{n}"})
    {:ok, site} = Registry.create_site(bp, %{name: "S #{n}", slug: "s-#{n}"})
    site
  end

  defp usec(%DateTime{microsecond: {us, _}} = dt), do: %{dt | microsecond: {us, 6}}

  # STRUCT-SHAPED inserts through `insert_all`, for the same reason
  # `DeployLedgerTest` uses them: `Deployment.changeset/2` refuses to cast
  # `status`, and the census needs rows pinned to an exact `inserted_at`.
  defp rows!(site, rows) do
    entries =
      Enum.map(rows, fn r ->
        at = usec(Map.get(r, :inserted_at, @from))

        %{
          id: Ecto.UUID.generate(),
          site_id: site.id,
          status: Map.get(r, :status, "failed"),
          stage: Map.get(r, :stage),
          failure_reason: Map.get(r, :failure_reason),
          environment: Map.get(r, :environment, "production"),
          content_rev: Map.get(r, :content_rev),
          inserted_at: at,
          updated_at: at
        }
      end)

    Repo.insert_all(Deployment, entries)
  end

  # EVERY cohort non-empty, on purpose. `classes`, `deferred`, `not_attempted`
  # and `sites` are LISTS, and an empty list contributes no nested path at all —
  # a fixture that left one empty would make this census blind to exactly the
  # rows it exists to watch, and would look like a clean payload while doing it.
  defp seed(site, deferrals) do
    rows!(site, [
      %{status: "failed", stage: "PLAN", failure_reason: @r500},
      %{status: "failed", stage: "BUILD", failure_reason: nil},
      %{status: "failed", stage: nil, failure_reason: @gh_push},
      %{status: "live", stage: nil},
      %{status: "queued", stage: nil},
      %{status: "cancelled", stage: nil}
    ])

    rows!(
      site,
      for _ <- 1..deferrals do
        %{status: "deferred", stage: "PLAN", failure_reason: @r409_coded}
      end
    )
  end

  # TWO sites, so `sites` carries more than one row and `total_sites` is a real
  # population rather than the constant 1.
  defp census(deferrals) do
    seed(site_fixture(), deferrals)
    seed(site_fixture(), 1)
    DeployLedger.census(@from, @to)
  end

  # ── The walk ─────────────────────────────────────────────────────────────
  #
  # Depth-unbounded and producer-agnostic: it cannot know or care which function
  # wrote a key, which is exactly why a helper cannot hide one from it. A struct
  # (`DateTime`) is a LEAF — its fields are the struct's contract, not this
  # payload's.
  @doc "Every key path in a term: `a.b` for a nested map, `a[].b` for a list row."
  @spec key_paths(term()) :: MapSet.t()
  def key_paths(term), do: term |> paths("") |> MapSet.new()

  defp paths(%_{}, _prefix), do: []

  defp paths(map, prefix) when is_map(map) do
    Enum.flat_map(map, fn {k, v} ->
      path = join(prefix, to_string(k))
      [path | paths(v, path)]
    end)
  end

  defp paths(list, prefix) when is_list(list),
    do: Enum.flat_map(list, &paths(&1, prefix <> "[]"))

  defp paths(_leaf, _prefix), do: []

  defp join("", key), do: key
  defp join(prefix, key), do: prefix <> "." <> key

  # The paths the AST census CAN bind to a Go decoder — computed from the same
  # extractor that census runs, never retyped, so this number tracks the walker
  # rather than a memory of it.
  defp ast_visible do
    census = Extract.payload(@ledger, {:census, 3})

    [
      MapSet.to_list(census.top),
      census.nested |> Map.get("window", MapSet.new()) |> Enum.map(&("window." <> &1)),
      @ledger
      |> Extract.payload({:site_row, 2})
      |> Map.fetch!(:top)
      |> Enum.map(&("sites[]." <> &1)),
      @ledger
      |> Extract.payload({:coverage_site_row, 1})
      |> Map.fetch!(:top)
      |> Enum.map(&("coverage_cohorts.never_covered_sites[]." <> &1))
    ]
    |> List.flatten()
    |> MapSet.new()
  end

  setup do
    # ABOVE and BELOW `min_sample` in one setup, so `deferral_wait`'s named
    # quantiles and its refusal arms are BOTH in the union. `refused/2` writes
    # the same three keys either way, so the union is small — but a refusal that
    # ever grows a key would otherwise be visible on one arm only.
    rich = census(DeployLedger.min_sample() + 10)
    thin = census(3)
    {:ok, emitted: MapSet.union(key_paths(rich), key_paths(thin))}
  end

  test "the walk FINDS every helper's own key — a zero here is a broken walk", ctx do
    missing =
      Enum.reject(@helper_produced, fn {_h, path} -> MapSet.member?(ctx.emitted, path) end)

    assert missing == [],
           """
           THE POSITIVE CONTROL FAILED. These helper-written paths are absent
           from the evaluated payload, so the register below is being compared
           against a walk that cannot see them:

           #{Enum.map_join(missing, "\n", fn {h, p} -> "  #{h} → #{p}" end)}

           Either the walk went blind, or the fixture stopped reaching a cohort
           (an empty list emits NO nested path). Fix the walk before touching
           the register — a green register over a blind walk is the exact
           failure this module exists to end.
           """

    assert MapSet.size(ctx.emitted) > length(@helper_produced)
  end

  test "the EVALUATED key set is exactly the register — both directions", ctx do
    registered = MapSet.new(@emitted_paths)
    unregistered = ctx.emitted |> MapSet.difference(registered) |> Enum.sort()
    missing = registered |> MapSet.difference(ctx.emitted) |> Enum.sort()

    assert unregistered == [],
           """
           UNREGISTERED: `DeployLedger.census/3` put #{length(unregistered)} key
           path(s) on the wire that @emitted_paths does not name:

           #{Enum.map_join(unregistered, "\n", &("  " <> &1))}

           A key inside a private helper reaches the wire exactly as a top-level
           one does. Add the path AND give it a Go decoder, or stop emitting it.
           """

    assert missing == [],
           """
           MISSING: @emitted_paths names #{length(missing)} key path(s) the wire
           no longer carries:

           #{Enum.map_join(missing, "\n", &("  " <> &1))}

           A dropped wire key is a reader that decodes nothing. Delete the row
           only after the reader is gone too.
           """
  end

  test "the register is a NAME check, not a count", _ctx do
    assert length(@emitted_paths) == length(Enum.uniq(@emitted_paths)),
           "@emitted_paths carries a duplicate path"

    assert Enum.sort(@emitted_paths) == @emitted_paths,
           "@emitted_paths is not sorted — a sorted register makes a diff readable"
  end

  test "c0: the AST census cannot see #{@ast_blind_paths} of the paths on this wire", ctx do
    blind = ctx.emitted |> MapSet.difference(ast_visible()) |> Enum.sort()

    assert length(blind) == @ast_blind_paths,
           """
           The AST census's blind spot moved: #{length(blind)} path(s) are
           invisible to it, @ast_blind_paths says #{@ast_blind_paths}.

           DOWN is the good direction and needs only a new pin. UP means a
           helper started writing to the wire behind the source-reading census
           — the shape dr-w32 filed — and needs a reason written beside the pin.

           #{Enum.map_join(blind, "\n", &("  " <> &1))}
           """

    # NON-VACUITY: the difference is only meaningful if the extractor answered
    # at all. A broken walker returns an empty payload and every path would look
    # blind.
    assert MapSet.size(ast_visible()) > 0,
           "the AST extractor returned NO paths — the blind count is measuring its own failure"
  end

  test "MUTATION: a probe key inside class_rows/3 is UNREGISTERED", ctx do
    # The wave-32 mutation, simulated at the walk rather than in the source: a
    # key added inside `class_rows/3` lands on every `classes[]` row. The
    # register must name it as UNREGISTERED, which is what both source-reading
    # censuses failed to do.
    refute MapSet.member?(ctx.emitted, "classes[].probe"),
           "the probe key is already on the wire — this arm is measuring a real emit, not a mutation"

    mutated = MapSet.put(ctx.emitted, "classes[].probe")
    unregistered = MapSet.difference(mutated, MapSet.new(@emitted_paths))

    assert MapSet.member?(unregistered, "classes[].probe"),
           "a probe key on a `classes[]` row did not surface as UNREGISTERED"
  end
end
