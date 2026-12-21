defmodule Barkpark.Tenancy.WorkspaceBundleShareLinkStripTest do
  @moduledoc """
  `ShareLinkStrip.strip/2` on the COPY text of a `documents` member (#36444):
  a folder row loses `shareLink` however its JSON spells the key, and every
  other row and field is left byte for byte.
  """
  use ExUnit.Case, async: true

  alias Barkpark.Tenancy.WorkspaceBundle.{CopyText, InvalidBundleError, ShareLinkStrip}

  @manifest %{"tables" => [%{"name" => "documents", "columns" => ~w(id type content)}]}

  defp member(rows), do: Enum.map_join(rows, &(Enum.join(&1, "\t") <> "\n"))

  defp contents(dump),
    do: dump |> List.wrap() |> CopyText.rows() |> Enum.map(&Jason.decode!(CopyText.value(&1, 2)))

  test "a folder row loses shareLink, an escaped key too; other rows stay as they were" do
    # `share\u004cink`: JSON for `shareLink`, as Postgres reads it.
    escaped = ~S({"kind":"folder","share) <> "\\u004c" <> ~S(ink":{"token":"t2"},"n":1.10})

    dump =
      member([
        [
          "1",
          "mediaCollection",
          CopyText.escape(~S({"kind":"folder","shareLink":{"token":"t1"}}))
        ],
        ["2", "mediaCollection", CopyText.escape(escaped)],
        ["3", "post", CopyText.escape(~S({"shareLink":{"token":"t3"}}))],
        ["4", "mediaCollection", CopyText.escape(~S({"kind":"folder"}))]
      ])

    {%{"documents" => out}, 2} = ShareLinkStrip.strip(@manifest, %{"documents" => dump})

    assert contents(out) == [
             %{"kind" => "folder"},
             %{"kind" => "folder", "n" => 1.1},
             %{"shareLink" => %{"token" => "t3"}},
             %{"kind" => "folder"}
           ]

    # The decimal keeps its digits, and the untouched rows keep their bytes.
    assert out =~ ~S("n":1.10)
    [_, _, row3, row4] = String.split(out, "\n", trim: true)
    [_, _, line3, line4] = String.split(dump, "\n", trim: true)
    assert {row3, row4} == {line3, line4}
  end

  test "a member with no folder link is returned as it was" do
    dump = member([["1", "mediaCollection", CopyText.escape(~S({"kind":"folder"}))]])
    dumps = %{"documents" => dump, "revisions" => "x"}

    assert ShareLinkStrip.strip(@manifest, dumps) == {dumps, 0}
    assert ShareLinkStrip.strip(%{"tables" => []}, dumps) == {dumps, 0}
  end

  test "revisions and mutation_events lose the folder's link before the write too" do
    manifest = %{
      "tables" => [
        %{"name" => "revisions", "columns" => ~w(id type content)},
        %{"name" => "mutation_events", "columns" => ~w(id type document)}
      ]
    }

    link = CopyText.escape(~S({"kind":"folder","shareLink":{"token":"t1"}}))
    dumps = %{"revisions" => member([["1", "mediaCollection", link]])}
    dumps = Map.put(dumps, "mutation_events", member([["2", "mediaCollection", link]]))

    {out, 2} = ShareLinkStrip.strip(manifest, dumps)
    assert contents(out["revisions"]) == [%{"kind" => "folder"}]
    assert contents(out["mutation_events"]) == [%{"kind" => "folder"}]
  end

  describe "CopyText.rows/1 (#36451)" do
    test "reads what COPY TO writes: an escaped return, an escaped trailing backslash" do
      # As COPY TO writes "a<CR><LF>b\": every byte escaped, two backslashes at the end.
      value = ~S(a\r\nb\\)
      rows = ["1\t#{value}\n2\t\\N\n"] |> CopyText.rows() |> Enum.to_list()
      assert [["1", ^value], ["2", "\\N"]] = rows
      assert CopyText.value(hd(rows), 1) == "a\r\nb\\"
    end

    for {name, bytes} <- [
          {"a row ended by a bare return", "1\ta\r2\tb\n"},
          {"a row ended by a return and a newline", "1\ta\r\n"},
          {"a value split by a backslash and a newline", "1\t{\"a\":1\\\n}\n"},
          {"three backslashes before the newline", "1\ta\\\\\\\n"}
        ] do
      test "refuses #{name}" do
        e =
          assert_raise InvalidBundleError, fn ->
            [unquote(bytes)] |> CopyText.rows() |> Enum.to_list()
          end

        assert e.code == "copy_rows_unreadable"
      end
    end

    test "reads an escaped backslash at the end of a field before the last" do
      # As COPY TO writes the value `a\` in the middle of a row: `a\\`, then a tab.
      rows = ["1\ta\\\\\tz\n"] |> CopyText.rows() |> Enum.to_list()
      assert [["1", "a\\\\", "z"]] = rows
      assert CopyText.value(hd(rows), 1) == "a\\"
    end

    # R3: Postgres reads a backslash before a raw tab as a tab inside the value,
    # so it would see one field where this splits two, and shift every later one.
    for {name, bytes} <- [
          {"one backslash before a tab", "1\ta\\\tb\tc\n"},
          {"three backslashes before a tab", "1\ta\\\\\\\tb\n"},
          {"a backslash before the first tab", "1\\\ta\tb\n"}
        ] do
      test "refuses #{name}" do
        e =
          assert_raise InvalidBundleError, ~r/backslash before a tab/, fn ->
            [unquote(bytes)] |> CopyText.rows() |> Enum.to_list()
          end

        assert e.code == "copy_rows_unreadable"
      end
    end

    test "a return split across chunks is refused too" do
      assert_raise InvalidBundleError, fn ->
        ["1\ta", "\r", "2\tb\n"] |> CopyText.rows() |> Enum.to_list()
      end
    end
  end
end
