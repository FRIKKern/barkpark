defmodule Barkpark.Tenancy.WorkspaceBundleShareLinkStripTest do
  @moduledoc """
  `ShareLinkStrip.strip/2` on the COPY text of a `documents` member (#36444):
  a folder row loses `shareLink` however its JSON spells the key, and every
  other row and field is left byte for byte.
  """
  use ExUnit.Case, async: true

  alias Barkpark.Tenancy.WorkspaceBundle.{CopyText, ShareLinkStrip}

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
end
