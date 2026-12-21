defmodule Barkpark.Content.AgilityPageTest do
  use ExUnit.Case, async: true

  alias Barkpark.Content.{AgilityPage, Document}

  @page %{"sections" => [%{"layout" => %{"mode" => "place"}, "blocks" => []}]}
  @other %{"sections" => [%{"layout" => %{"mode" => "flow"}, "blocks" => []}]}

  # Removing the sections leaves only the stored base to identify the page.
  defp replace_sections(base) do
    AgilityPage.check("page", base, %{"sections" => [], "values" => []}, api_shape_checks: true)
  end

  test "validates a stored Seam 1 page supplied as raw content" do
    assert {:error, {:validation_failed, "document", %{"values" => [_]}, _}} =
             replace_sections(@page)
  end

  test "validates a stored Seam 1 page returned as raw content by a lazy lookup" do
    assert {:error, {:validation_failed, "document", %{"values" => [_]}, _}} =
             replace_sections(fn -> @page end)
  end

  test "validates a stored document directly and through a lazy lookup" do
    document = %Document{content: @page}

    assert {:error, {:validation_failed, "document", %{"values" => [_]}, _}} =
             replace_sections(document)

    assert {:error, {:validation_failed, "document", %{"values" => [_]}, _}} =
             replace_sections(fn -> document end)
  end

  test "leaves other page layouts alone for direct and lazy raw content" do
    assert :ok = replace_sections(@other)
    assert :ok = replace_sections(fn -> @other end)
  end
end
