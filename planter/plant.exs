# From api/: elixir ../planter/plant.exs <sjekk | group a|b|c|d>
# Plants one fault at a time, runs the tests that are left for that rule, and puts the file back.
# RED = a named test failed. GREEN = the fault was not seen. NO RUN = it did not compile, or ran out of time.
defmodule Plant do
  def run(["sjekk"]) do
    bad = for p <- plants(), {f, old, _new} <- p.edits, n = count(f, old), n != 1, do: {p.id, f, n}
    IO.puts("#{length(plants())} plants, #{length(bad)} with a text that is not there exactly once")
    Enum.each(bad, &IO.inspect/1)
    if bad != [], do: System.halt(1)
  end

  def run([group]) do
    list = Enum.filter(plants(), &(&1.group == group))
    if list == [], do: raise("no plants in group #{group}")
    lines = list |> Enum.flat_map(& &1.tests) |> Enum.uniq()
    {kind, out} = mix(lines)
    IO.puts("CONTROL group #{group}: #{kind} #{sum(out)}")

    if kind != "GREEN" do
      IO.puts(tail(out, 80))
      System.halt(1)
    end

    kinds = Enum.map(list, &one/1)
    IO.puts("SUM group #{group}: " <> inspect(Enum.frequencies(kinds)))
  end

  defp one(p) do
    was = for {f, _, _} <- p.edits, uniq: true, do: {f, File.read!(f)}

    try do
      for {f, old, new} <- p.edits do
        if count(f, old) != 1, do: raise("#{p.id}: the text is not there exactly once in #{f}")
        File.write!(f, String.replace(File.read!(f), old, new))
      end

      {kind, out} = mix(p.tests)
      IO.puts("\n=== #{kind} #{p.id}: #{p.rule}\n    expected: #{p.expect}\n    #{sum(out)}")
      for [_, name] <- Regex.scan(~r/^ +\d+\) (test .*)$/m, out), do: IO.puts("    failed: #{name}")
      IO.puts(if kind == "RED", do: first_failure(out), else: tail(out, 25))
      kind
    after
      for {f, text} <- was, do: File.write!(f, text)
    end
  end

  defp mix(args) do
    {out, code} = System.cmd("timeout", ["420", "mix", "test" | args], stderr_to_stdout: true)

    cond do
      sum(out) == "" -> {"NO RUN", out}
      code == 0 -> {"GREEN", out}
      code == 124 -> {"NO RUN", out}
      true -> {"RED", out}
    end
  end

  defp count(f, text), do: length(String.split(File.read!(f), text)) - 1
  defp tail(out, n), do: out |> String.split("\n") |> Enum.take(-n) |> Enum.join("\n")

  defp sum(out) do
    case Regex.run(~r/^.*\btests?, \d+ failures?.*$/m, out) do
      [line] -> line
      nil -> ""
    end
  end

  defp first_failure(out) do
    lines = String.split(out, "\n")
    at = Enum.find_index(lines, &(&1 =~ ~r/^ +1\) test /)) || 0
    lines |> Enum.slice(at, 22) |> Enum.map_join("\n", &("    | " <> String.slice(&1, 0, 220)))
  end

  @studio "test/barkpark_web/live/studio/"
  @handlers "lib/barkpark_web/live/studio/studio_live/handlers/"
  @touch "test/barkpark/content/stale_write_touch_compare_test.exs"
  @groq "test/barkpark_web/controllers/groq_large_dataset_test.exs"
  @source "lib/barkpark/groq/document_source.ex"
  @pool "test/barkpark/search/documents_retriever_bounded_pool_test.exs"
  @explain ~S"""
    test "EXPLAIN gate: the word match and the title match each use their own index" do
  """

  defp plants do
    [
      %{
        id: "digest-title",
        group: "a",
        rule: "B's note is not written over when only the title is unsaved",
        tests: [@studio <> "row_confirmed_digest_test.exs:306"],
        expect: "A's post is not held, or B's note is gone",
        edits: [
          {@handlers <> "lifecycle.ex",
           ~S"""
                   |> RemoteValues.push_rows(local, form)
                   |> RemoteValues.note_rows(base, theirs, form)
                   |> RichTextRemote.push(local, form)
           """,
           ~S"""
                   |> RemoteValues.note_rows(base, theirs, form)
                   |> RichTextRemote.push(local, form)
           """}
        ]
      },
      %{
        id: "map-of",
        group: "a",
        rule: "a row in a map-of array is found",
        tests: [@studio <> "row_confirmed_digest_test.exs:193"],
        expect: "the map run red, the list run green",
        edits: [
          {@handlers <> "row_path.ex",
           ~S"""
               of = if is_list(of), do: of, else: [of]
           """,
           ~S"""
               of = if is_list(of), do: of, else: []
           """}
        ]
      },
      %{
        id: "inc",
        group: "d",
        rule: "inc reads the field it changes",
        tests: [@touch <> ":193", @touch <> ":233"],
        expect: "the inc run red: no field conflict",
        edits: [
          {"lib/barkpark/content/mutations.ex",
           ~S"""
             @keyed_patch_ops ~w(set setIfMissing inc dec append prepend)
           """,
           ~S"""
             @keyed_patch_ops ~w(set setIfMissing dec append prepend)
           """}
        ]
      },
      %{
        id: "figure-child",
        group: "d",
        rule: "a figure's child is a block the fence sees",
        tests: [@touch <> ":281", @touch <> ":313"],
        expect: "the stale caption is not refused",
        edits: [
          {"lib/barkpark/portable_doc/patch.ex",
           ~S"""
                 {:figure, child} -> [{"child", [child]}]
           """,
           ~S"""
                 {:figure, _child} -> []
           """}
        ]
      },
      %{
        id: "body-blocks",
        group: "a",
        rule: "a body block list is the document's own",
        tests: [@touch <> ":658"],
        expect: "not refused, the other editor's body is gone",
        edits: [
          {"lib/barkpark/content/mutations/field_fence.ex",
           ~S"""
             defp own_body(%{"blocks" => blocks, "body" => %{} = body}) when is_list(blocks),
               do: {:around_blocks, Map.drop(body, ["blocks", "html"])}
           """,
           ~S"""
             defp own_body(%{"body" => %{}}), do: {:around_blocks, %{}}
           """}
        ]
      },
      %{
        id: "reference",
        group: "a",
        rule: "a reference in a payload is not a block",
        tests: [@touch <> ":576"],
        expect: "refused where :ok is asked for",
        edits: [
          {"lib/barkpark/content/papers/block_ops/block_fence.ex",
           ~S"""
               (below_block ++ written) |> Enum.flat_map(&subtree_ids/1) |> Enum.uniq()
           """,
           ~S"""
               refs = for p <- payloads(op), {_k, %{"id" => id}} <- p, do: id
               refs ++ ((below_block ++ written) |> Enum.flat_map(&subtree_ids/1) |> Enum.uniq())
           """}
        ]
      },
      %{
        id: "hold-before",
        group: "a",
        rule: "a second hold keeps B's words, B saved before (line in lifecycle)",
        tests: [@studio <> "object_rich_text_held_again_test.exs"],
        expect: "a control run red. GREEN here: hold-before-2 decides",
        edits: [
          {@handlers <> "lifecycle.ex",
           ~S"""
                   |> RichTextRemote.push_held(base, theirs)
                   |> TextConfirmed.redrawn(socket)
           """,
           ~S"""
                   |> TextConfirmed.redrawn(socket)
           """}
        ]
      },
      %{
        id: "hold-before-2",
        group: "a",
        rule: "a second hold keeps B's words, B saved before (the whole function)",
        tests: [@studio <> "object_rich_text_held_again_test.exs"],
        expect: "a control run red",
        edits: [
          {@handlers <> "rich_text_remote.ex",
           ~S"""
             def push_held(socket, old, new) do
           """,
           ~S"""
             def push_held(socket, _old, nil), do: socket
             def push_held(socket, _old, %{}), do: socket

             def push_held(socket, old, new) do
           """}
        ]
      },
      %{
        id: "hold-under-lock",
        group: "a",
        rule: "a second hold keeps B's words, B saved under the lock",
        tests: [@studio <> "object_rich_text_held_again_test.exs"],
        expect: "an under_lock run red",
        edits: [
          {@handlers <> "rich_text_remote/under_lock.ex",
           ~S"""
                   rehold(s, acts, {name, path}, list(before), FormPath.get(posted_doc, path))
           """,
           ~S"""
                   {s, acts}
           """}
        ]
      },
      %{
        id: "lost-rich-text",
        group: "a",
        rule: "rich text typed in a row B removed is shown as lost",
        tests: [
          @studio <> "lost_banner_keyless_own_removal_test.exs:319",
          @studio <> "lost_banner_keyless_own_removal_test.exs:332"
        ],
        expect: "the rt runs red, the note runs green",
        edits: [
          {@handlers <> "fields.ex",
           ~S"""
                 RichTextRemote.DroppedRows.typed(leaves, owners, removed) ++
           """,
           ~S"""
                 Enum.take(RichTextRemote.DroppedRows.typed(leaves, owners, removed), 0) ++
           """}
        ]
      },
      %{
        id: "stale-note",
        group: "a",
        rule: "a stale note autosaved and then saved is not written over the other row",
        tests: [@studio <> "keyless_row_same_rich_text_test.exs:249"],
        expect: "the note is written over P",
        edits: [
          {@handlers <> "keyless_row_draw.ex",
           ~S"""
               rows = RowDrew.over(form, RowDrew.posted(drew), lengths, keys)
           """,
           ~S"""
               _ = drew
               rows = RowDrew.over(form, RowDrew.posted([]), lengths, keys)
           """}
        ]
      },
      %{
        id: "word-index",
        group: "b",
        rule: "the word match has its index",
        tests: [@pool <> ":168"],
        expect: "the first assertion red",
        edits: [
          {@pool, @explain,
           @explain <> ~s|    Repo.query!("DROP INDEX documents_search_vector_idx")\n|}
        ]
      },
      %{
        id: "title-index-both",
        group: "b",
        rule: "the title match has its index, both title indexes gone",
        tests: [@pool <> ":168"],
        expect: "the second assertion red",
        edits: [
          {@pool, @explain,
           @explain <>
             ~s|    Repo.query!("DROP INDEX documents_title_trgm_idx, documents_title_trgm_gist_idx")\n|}
        ]
      },
      %{
        id: "title-index-gin",
        group: "b",
        rule: "the title match has its index, only the GIN index gone",
        tests: [@pool <> ":168"],
        expect: "GREEN is possible: then the test must name the index exactly",
        edits: [
          {@pool, @explain,
           @explain <> ~s|    Repo.query!("DROP INDEX documents_title_trgm_idx")\n|}
        ]
      },
      %{
        id: "references-index",
        group: "b",
        rule: "references() can use its index",
        tests: [@groq <> ":161"],
        expect: "the plan does not name documents_content_refs_idx",
        edits: [
          {@source,
           ~S"""
                   "jsonb_path_query_array(?, 'strict $.** \\? (exists(@._ref))._ref') \\?| ?",
           """,
           ~S"""
                   "jsonb_path_query_array(?, 'lax $.** \\? (exists(@._ref))._ref') \\?| ?",
           """}
        ]
      },
      %{
        id: "path-index",
        group: "b",
        rule: "in, element tests and content tests can use the path index",
        tests: [@groq <> ":540", @groq <> ":947", @groq <> ":1308"],
        expect: "three red: plans without documents_content_path_idx",
        edits: [
          {@source,
           ~S"""
                 fragment("? @\\? CAST(? AS jsonpath)", c.content, type(^path, :string))
           """,
           ~S"""
                 fragment("(? || '{}'::jsonb) @\\? CAST(? AS jsonpath)", c.content, type(^path, :string))
           """}
        ]
      },
      %{
        id: "or-narrows",
        group: "b",
        rule: "an or narrows",
        tests: [@groq <> ":947"],
        expect: "no BitmapOr",
        edits: [
          {@source,
           ~S"""
             defp check_narrowing({:or, []}, _perspective), do: dynamic(false)
           """,
           ~S"""
             defp check_narrowing({:or, _}, p) when p != nil, do: dynamic(true)
           """}
        ]
      },
      %{
        id: "long-list",
        group: "b",
        rule: "a long list is one probe per value",
        tests: [@groq <> ":1126"],
        expect: "no probe per value",
        edits: [
          {@source,
           ~S"""
             @probe_join_min_values 8
           """,
           ~S"""
             @probe_join_min_values 1_000_000
           """}
        ]
      },
      %{
        id: "rows-once",
        group: "b",
        rule: "the rows are read once",
        tests: [@groq <> ":1242"],
        expect: "the SQL text has no OFFSET 0 copy",
        edits: [
          {@source,
           ~S"""
                 c in fragment("SELECT (? #> '{}') AS content OFFSET 0", d.content),
           """,
           ~S"""
                 c in fragment("SELECT ? AS content", d.content),
           """}
        ]
      },
      %{
        id: "slice-stops",
        group: "b",
        rule: "an unordered slice stops at the chunk that fills it",
        tests: [@groq <> ":660"],
        expect: "more than one read",
        edits: [
          {@source,
           ~S"""
                   do: {:halt, Enum.take(kept, take)},
                   else: {:cont, kept}
           """,
           ~S"""
                   do: {:cont, Enum.take(kept, take)},
                   else: {:cont, kept}
           """}
        ]
      },
      %{
        id: "plain-keys",
        group: "b",
        rule: "a projection of plain keys sends only those keys",
        tests: [@groq <> ":1283"],
        expect: "no read by key",
        edits: [
          {@source,
           ~S"""
             @max_read_fields 200
           """,
           ~S"""
             @max_read_fields 0
           """}
        ]
      },
      %{
        id: "wait-same-rich-text",
        group: "c",
        rule: "the wait sees a view that did not arrive",
        tests: [@studio <> "keyless_row_same_rich_text_test.exs"],
        expect: "every test that waits red: did not bring A number",
        edits: [
          {@studio <> "keyless_row_same_rich_text_test.exs",
           ~S"""
               newest = assigns[:editor_rt_seq]
           """,
           ~S"""
               newest = assigns[:editor_rt_seq] + 1
           """}
        ]
      },
      %{
        id: "wait-stale-post",
        group: "c",
        rule: "the wait sees a view that did not arrive",
        tests: [@studio <> "keyless_row_stale_post_test.exs"],
        expect: "every test that waits red: did not bring A number",
        edits: [
          {@studio <> "keyless_row_stale_post_test.exs",
           ~S"""
               newest = assigns[:editor_rt_seq]
           """,
           ~S"""
               newest = assigns[:editor_rt_seq] + 1
           """}
        ]
      }
    ]
  end
end

Plant.run(System.argv())
