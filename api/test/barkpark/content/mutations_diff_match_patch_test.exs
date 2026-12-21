defmodule Barkpark.Content.MutationsDiffMatchPatchTest do
  @moduledoc """
  task-81fdb9df6eb27d97: the mutate route takes Sanity's `diffMatchPatch` op,
  so two editors typing in one Portable Text span both keep their text. The
  patch strings and expected results here, and in
  `test/fixtures/diff_match_patch/sanity_vectors.json` (115 cases: fuzzy
  placement, failed hunks, emoji, pastes and long deletions), were made with
  @sanity/diff-match-patch 3.2.1: `makePatches(base, mine)`, then
  `applyPatches` on the text another editor had changed meanwhile.
  """
  use Barkpark.DataCase, async: true

  alias Barkpark.{Content, TenancyFixtures}
  alias Barkpark.Content.{DiffMatchPatch, Warnings}

  @golden [
    {"typing at the end", "@@ -4,8 +4,9 @@\n lo world\n+!\n", "Hello world", "Hello world!",
     [true]},
    {"two editors, one span", "@@ -12,8 +12,14 @@\n rown fox\n+ jumps\n",
     "The very quick brown fox", "The very quick brown fox jumps", [true]},
    {"delete while the other types", "@@ -1,14 +1,8 @@\n The \n-quick \n brow\n",
     "The quick brown fox jumps high", "The brown fox jumps high", [true]},
    {"multi-byte", "@@ -3,16 +3,24 @@\n %C3%A5b%C3%A6r og \n+laks og \n %C3%B8rret\n",
     "blåbær, og ørret", "blåbær, og laks og ørret", [true]},
    {"emoji", "@@ -1,15 +1,19 @@\n smile %F0%9F%98%80\n+%F0%9F%98%80\n  here\n",
     "smile 😀 here now", "smile 😀😀 here now", [true]},
    {"context gone", "@@ -1,8 +1,9 @@\n abcd\n+X\n efgh\n", "zzzzzzzzzzzzzzzz",
     "zzzzzzzzzzzzzzzz", [false]},
    {"two hunks after a deletion",
     "@@ -1,12 +1,8 @@\n one \n-two \n thre\n@@ -51,8 +51,9 @@\n n twelve\n+!\n",
     "one two three four five six seven eight nine ten eleven twelve",
     "one three four five six seven eight nine ten eleven twelve!", [true, true]}
  ]

  test "applies patches as @sanity/diff-match-patch does" do
    for {name, patch, current, result, applied} <- @golden do
      assert DiffMatchPatch.apply(patch, current) == {:ok, result, applied}, name
    end

    assert DiffMatchPatch.apply("not a patch", "text") == :error
  end

  test "matches @sanity/diff-match-patch on every pinned vector" do
    vectors =
      "test/fixtures/diff_match_patch/sanity_vectors.json" |> File.read!() |> Jason.decode!()

    assert length(vectors) > 100

    for %{"patch" => patch, "current" => current, "result" => result, "applied" => applied} <-
          vectors do
      assert DiffMatchPatch.apply(patch, current) == {:ok, result, applied},
             "patch #{inspect(patch)} on #{inspect(current)}"
    end
  end

  test "an offset inside a character of the text as it is now is a hint, and the context places the hunk" do
    # task-4ea9e7a54ca8bb04: another editor typed æ before my place, so my
    # byte offset 12 is the second byte of æ in the text the server holds.
    typed = "@@ -13,8 +13,9 @@\n cdefghij\n+X\n"

    assert DiffMatchPatch.apply(typed, "01234567890æcdefghij") ==
             {:ok, "01234567890æcdefghijX", [true]}

    # Inside a 4-byte emoji, and inside the last part of a ZWJ family.
    for before <- ["0123456789😀", "012👨‍👩‍👧", "0123456789e\u0301"] do
      assert DiffMatchPatch.apply(typed, before <> "cdefghij") ==
               {:ok, before <> "cdefghijX", [true]},
             before
    end

    # The context is in two places: the one nearest the hint takes the hunk.
    assert DiffMatchPatch.apply(
             "@@ -13,8 +13,9 @@\n cdef\n+X\n ghij\n",
             "cdefghij 01æcdefghij and far away cdefghij"
           ) == {:ok, "cdefghij 01æcdefXghij and far away cdefghij", [true]}

    # An earlier hunk moves the later one, whose own offset is inside ø.
    assert DiffMatchPatch.apply(
             "@@ -1,4 +1,5 @@\n+A\n 0123\n@@ -13,8 +14,9 @@\n cdefghij\n+X\n",
             "012345678901øcdefghij"
           ) == {:ok, "A012345678901øcdefghijX", [true, true]}

    # An offset past the end is the end.
    assert DiffMatchPatch.apply("@@ -113,8 +113,9 @@\n cdefghij\n+X\n", "0æcdefghij") ==
             {:ok, "0æcdefghijX", [true]}

    # No context anywhere: still not applied, wherever the offset falls.
    assert DiffMatchPatch.apply(typed, "01234567890æzzzzzzzz") ==
             {:ok, "01234567890æzzzzzzzz", [false]}

    # Bytes that are not text are refused, not crashed on.
    assert DiffMatchPatch.apply(typed, <<"01234567890", 0xC3, "cdefghij">>) == :error
    assert DiffMatchPatch.apply("@@ -13,8 +13,9 @@\n %FF%C3\n", "01234567890æcdefghij") == :error
  end

  # task-8db238f9fb7ddd8d (#28271): an emoji before the hunk. TanStack's
  # merge3 hands `makePatches(base, mine)` straight to `applyPatches`, which
  # reads the objects' UTF-16 starts as byte offsets, and so refuses the hunk
  # (@sanity/diff-match-patch 3.2.1, allowExceedingIndices). The patch text,
  # parsed, carries real byte offsets, and the library places it.
  test "apply_patches/2 applies Make's objects as applyPatches applies makePatches'" do
    base = "one x \n\n Hello ,  😀 First a words ran"
    mine = "one x \n\n Hello ,  😀 First aworldrds ran"
    theirs = "one x \n\n Hello ,  😀 First æble😀ords ran"

    patch = DiffMatchPatch.Make.text(units(base), units(mine))
    assert patch == "@@ -27,12 +27,14 @@\n st a\n- \n wor\n+ldr\n ds r\n"

    patches = DiffMatchPatch.Make.patches(units(base), units(mine))
    assert DiffMatchPatch.apply_patches(patches, theirs) == {:ok, theirs, [false]}

    # applyPatches(parsePatch(patch), theirs, {allowExceedingIndices: true}).
    assert DiffMatchPatch.apply(patch, theirs) ==
             {:ok, "one x \n\n Hello ,  😀 First æble😀oldrrds ran", [true]}

    # Without a character over one byte before the hunk the two agree.
    hello = DiffMatchPatch.Make.patches(units("Hello world"), units("Hello world!"))
    assert DiffMatchPatch.apply_patches(hello, "Hello world") == {:ok, "Hello world!", [true]}
  end

  # A hunk's object start is into base with the hunks before it made, so
  # after hunk 1 turns "o" (1 byte) into "ø" (2 bytes) hunk 2 starts at 22
  # units where its header says byte 23. In a run of a's both match, so each
  # lands where it looks (@sanity/diff-match-patch 3.2.1, node).
  test "apply_patches/2 starts a hunk after a multi-byte change where the library does" do
    a = String.duplicate("a", 50)
    base = "Hello there. " <> a
    mine = "Hellø there. " <> String.duplicate("a", 25) <> "b" <> String.duplicate("a", 25)

    patches = DiffMatchPatch.Make.patches(units(base), units(mine))
    assert Enum.map(patches, &{&1.start1, &1.start2}) == [{0, 0}, {22, 22}]

    # applyPatches(makePatches(base, mine), base, {allowExceedingIndices: true})
    assert DiffMatchPatch.apply_patches(patches, base) ==
             {:ok,
              "Hellø there. " <> String.duplicate("a", 25) <> "b" <> String.duplicate("a", 25),
              [true, true]}

    # applyPatches(parsePatch(stringifyPatches(...)), base, ...)
    assert DiffMatchPatch.apply(DiffMatchPatch.Make.text(units(base), units(mine)), base) ==
             {:ok,
              "Hellø there. " <> String.duplicate("a", 26) <> "b" <> String.duplicate("a", 24),
              [true, true]}
  end

  defp units(s) do
    for <<u::16 <- :unicode.characters_to_binary(s, :utf8, {:utf16, :big})>>, do: u
  end

  test "work past the limits is refused, not done" do
    %{patch_bytes: bytes, hunks: hunks, text_units: units, fuzzy_units: fuzzy} =
      DiffMatchPatch.limits()

    long = String.duplicate("ab", div(units, 2) + 1)
    assert {:error, :limit, _} = DiffMatchPatch.apply("@@ -1,2 +1,3 @@\n ab\n+c\n", long)

    big_patch = "@@ -1,2 +1,3 @@\n ab\n+" <> String.duplicate("c", bytes) <> "\n"
    assert {:error, :limit, _} = DiffMatchPatch.apply(big_patch, "ab")

    many = Enum.map_join(1..(hunks + 1), fn _ -> "@@ -1,2 +1,3 @@\n ab\n+c\n" end)
    assert {:error, :limit, _} = DiffMatchPatch.apply(many, "ab")

    # A long deletion whose text changed meanwhile: its diff is over budget.
    base = for i <- 1..(fuzzy + 200), into: "", do: <<?a + rem(i * 7, 26)>>

    changed =
      base
      |> String.graphemes()
      |> Enum.with_index()
      |> Enum.map_join(fn {c, i} -> if rem(i, 9) == 0, do: "Z", else: c end)

    patch = "@@ -1,#{byte_size(base)} +1,0 @@\n-" <> base <> "\n"
    assert {:error, :limit, message} = DiffMatchPatch.apply(patch, changed)
    assert message =~ "units of diff"
  end

  describe "the mutate route" do
    @ds "dmp"
    @span ~s|body[_key=="b1"].children[_key=="s1"].text|

    setup do
      {ws, project} = TenancyFixtures.ensure_default_scope!()
      scope = [workspace_id: ws.id, project_id: project.id]

      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => "post",
            "title" => "Post",
            "visibility" => "public",
            "fields" => [%{"name" => "body", "type" => "json"}]
          },
          @ds,
          scope
        )

      body = [
        %{
          "_key" => "b1",
          "_type" => "block",
          "children" => [%{"_key" => "s1", "_type" => "span", "text" => "The quick brown fox"}]
        }
      ]

      {:ok, doc} =
        Content.create_document(
          "post",
          %{"doc_id" => "p1", "content" => %{"body" => body}},
          @ds,
          scope
        )

      %{scope: scope, rev: doc.rev}
    end

    defp mutate(patch, scope),
      do: Content.apply_mutations([%{"patch" => Map.put(patch, "id", "drafts.p1")}], @ds, scope)

    defp span_text(scope) do
      {:ok, doc} = Content.get_document("drafts.p1", "post", @ds, scope)
      [%{"children" => [%{"text" => text}]}] = doc.content["body"]
      text
    end

    test "two editors typing in one span both keep their text", %{scope: scope} do
      # Editor A typed "very " (as a set); editor B's patch was made before that.
      assert {:ok, _} = mutate(%{"set" => %{@span => "The very quick brown fox"}}, scope)

      assert {:ok, _} =
               mutate(
                 %{"diffMatchPatch" => %{@span => "@@ -12,8 +12,14 @@\n rown fox\n+ jumps\n"}},
                 scope
               )

      assert span_text(scope) == "The very quick brown fox jumps"
    end

    test "a patch made before another editor typed æ ahead of it still lands", %{scope: scope} do
      assert {:ok, _} = mutate(%{"set" => %{@span => "01234567890æcdefghij"}}, scope)

      assert {:ok, _} =
               mutate(
                 %{"diffMatchPatch" => %{@span => "@@ -13,8 +13,9 @@\n cdefghij\n+X\n"}},
                 scope
               )

      assert span_text(scope) == "01234567890æcdefghijX"
    end

    test "a hunk that no longer matches leaves the text as it is", %{scope: scope} do
      assert {:ok, _} =
               mutate(
                 %{"diffMatchPatch" => %{@span => "@@ -1,8 +1,9 @@\n abcd\n+X\n efgh\n"}},
                 scope
               )

      assert span_text(scope) == "The quick brown fox"

      # A path that holds no string is left alone too.
      assert {:ok, _} =
               mutate(
                 %{"diffMatchPatch" => %{~s|body[_key=="b1"].children| => "@@ -1 +1 @@\n-a\n"}},
                 scope
               )

      assert span_text(scope) == "The quick brown fox"
    end

    test "a hunk that did not land is named, with the path, in a warning", %{scope: scope} do
      lands = "@@ -1,3 +1,4 @@\n The\n+!\n"
      gone = "@@ -10,4 +11,5 @@\n zzzz\n+Y\n"
      gone_too = "@@ -1,4 +1,5 @@\n abcd\n+X\n"

      assert [] == skipped_warnings(%{@span => lands}, scope)
      assert span_text(scope) == "The! quick brown fox"

      assert [%{severity: "warning", message: message}] =
               skipped_warnings(%{@span => lands <> gone}, scope)

      assert message =~ inspect(@span)
      assert message =~ "[1]"
      assert span_text(scope) == "The!! quick brown fox"

      assert [%{message: message}] = skipped_warnings(%{@span => gone_too <> gone}, scope)
      assert message =~ inspect(@span)
      assert message =~ "[0, 1]"
      assert span_text(scope) == "The!! quick brown fox"
    end

    test "Sanity's patch text from #28271 lands, so no hunk is named", %{scope: scope} do
      # The mutate route takes patch text, which the library places (the
      # refusal in task-8db238f9fb7ddd8d is merge3's patch objects only).
      text = "one x \n\n Hello ,  😀 First æble😀ords ran"
      assert {:ok, _} = mutate(%{"set" => %{@span => text}}, scope)

      assert [] ==
               skipped_warnings(
                 %{@span => "@@ -27,12 +27,14 @@\n st a\n- \n wor\n+ldr\n ds r\n"},
                 scope
               )

      assert span_text(scope) == "one x \n\n Hello ,  😀 First æble😀oldrrds ran"
    end

    defp skipped_warnings(dmp, scope) do
      Warnings.reset()
      assert {:ok, _} = mutate(%{"diffMatchPatch" => dmp}, scope)
      Enum.filter(Warnings.drain(), &(&1.code == "patch.hunks_skipped"))
    end

    test "past a limit the batch answers 422 and the text stays", %{scope: scope} do
      too_many = Enum.map_join(1..101, fn _ -> "@@ -1,2 +1,3 @@\n Th\n+X\n" end)

      assert {:error, {:validation_failed, "diffMatchPatch", %{"diffMatchPatch" => [message]}, _}} =
               mutate(%{"diffMatchPatch" => %{@span => too_many}}, scope)

      assert message =~ "over 100 hunks"
      assert span_text(scope) == "The quick brown fox"

      assert {:error, {:validation_failed, "diffMatchPatch", _, _}} =
               mutate(%{"diffMatchPatch" => %{@span => "not a patch"}}, scope)
    end

    # task-7eaa54459d6c72a5: a later write of the span is another editor's text.
    # Under fence: fields the patch's path is fenced like any other: 422, text kept.
    test "with fence: fields a stale ifRevisionID refuses a diffMatchPatch whose span changed",
         %{scope: scope, rev: rev} do
      assert {:ok, _} = mutate(%{"set" => %{@span => "The very quick brown fox"}}, scope)
      patch = %{"diffMatchPatch" => %{@span => "@@ -12,8 +12,14 @@\n rown fox\n+ jumps\n"}}

      assert {:error, {:rev_mismatch, _}} = mutate(Map.put(patch, "ifRevisionID", rev), scope)

      assert {:error, {:field_conflict, %{fields: ["body"], expected: ^rev}}} =
               mutate(patch |> Map.put("ifRevisionID", rev) |> Map.put("fence", "fields"), scope)

      assert span_text(scope) == "The very quick brown fox"

      # Unfenced, the same patch still merges into the text as it is now.
      assert {:ok, _} = mutate(patch, scope)
      assert span_text(scope) == "The very quick brown fox jumps"
    end

    test "ifRevisionID fences the patch", %{scope: scope, rev: rev} do
      patch = %{"diffMatchPatch" => %{@span => "@@ -12,8 +12,14 @@\n rown fox\n+ jumps\n"}}

      assert {:ok, _} = mutate(Map.put(patch, "ifRevisionID", rev), scope)
      assert span_text(scope) == "The quick brown fox jumps"

      assert {:error, {:rev_mismatch, _}} = mutate(Map.put(patch, "ifRevisionID", rev), scope)
      assert span_text(scope) == "The quick brown fox jumps"
    end
  end
end
