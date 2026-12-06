defmodule Barkpark.Plugins.OnixEdit.ImporterTextTest do
  use ExUnit.Case, async: true

  @moduledoc """
  ONIX 3.0 lets `<Text>` carry XHTML (`textformat="05"`) or inline markup.
  The importer reads the whole string value of `<Text>`, so a blurb sent
  as paragraphs, or with `<em>` in it, keeps every word.
  """

  alias Barkpark.Plugins.OnixEdit.Importer

  defp xml(text_element) do
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <ONIXMessage>
      <Product>
        <RecordReference>text-test-1</RecordReference>
        <NotificationType>03</NotificationType>
        <CollateralDetail>
          <TextContent>
            <TextType>03</TextType>
            <ContentAudience>00</ContentAudience>
            #{text_element}
          </TextContent>
        </CollateralDetail>
      </Product>
    </ONIXMessage>
    """
  end

  defp imported_text(text_element) do
    {:ok, [product]} = Importer.parse(xml(text_element))
    [text_content | _] = product["collateralDetail"]["textContents"]
    text_content["text"]["nob"]
  end

  test "an XHTML paragraph pair imports with both paragraphs" do
    text =
      imported_text("""
      <Text textformat="05" language="nob">
        <p>One.</p>
        <p>Two.</p>
      </Text>
      """)

    assert text == "One.\nTwo."
  end

  test "inline em keeps the words before, inside and after it" do
    assert imported_text(~s(<Text language="nob">Intro <em>bold</em> rest</Text>)) ==
             "Intro bold rest"
  end

  test "br and list items each start a new line" do
    assert imported_text(
             ~s(<Text textformat="05" language="nob">A<br/>B<ul><li>C</li><li>D</li></ul></Text>)
           ) == "A\nB\nC\nD"
  end

  defp imported_source_title(source_title_element) do
    xml =
      String.replace(
        xml(~s(<Text language="nob">Omtale.</Text>)),
        "</TextContent>",
        source_title_element <> "</TextContent>"
      )

    {:ok, [product]} = Importer.parse(xml)
    [text_content | _] = product["collateralDetail"]["textContents"]
    text_content["textSourceTitle"]
  end

  test "an ONIX 3.0 SourceTitle reads into textSourceTitle" do
    assert imported_source_title("<SourceTitle>Bokanmeldelser</SourceTitle>") == "Bokanmeldelser"
  end

  test "an ONIX 2.1 TextSourceTitle from an older feed still reads into textSourceTitle" do
    assert imported_source_title("<TextSourceTitle>Bokanmeldelser</TextSourceTitle>") ==
             "Bokanmeldelser"
  end

  test "a plain text comes back unchanged" do
    assert imported_text(~s(<Text language="nob">En medrivende roman.</Text>)) ==
             "En medrivende roman."
  end
end
