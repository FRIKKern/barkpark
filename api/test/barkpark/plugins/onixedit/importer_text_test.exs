defmodule Barkpark.Plugins.OnixEdit.ImporterTextTest do
  use ExUnit.Case, async: true

  @moduledoc """
  ONIX 3.0 lets a `<Text>` carry XHTML (textformat 05) or inline markup.
  The importer keeps every word, with block elements on their own lines,
  so such a blurb is not dropped or cut short.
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

  defp blurb(text_element) do
    {:ok, [product]} = Importer.parse(xml(text_element))
    [tc | _] = product["collateralDetail"]["textContents"]
    tc["text"]["nob"]
  end

  test "an XHTML paragraph pair keeps both paragraphs on their own lines" do
    text = """
    <Text language="nob" textformat="05">
      <p>One.</p>
      <p>Two.</p>
    </Text>
    """

    assert blurb(text) == "One.\nTwo."
  end

  test "inline em markup keeps the words around and inside it" do
    assert blurb(~s(<Text language="nob">Intro <em>bold</em> rest</Text>)) ==
             "Intro bold rest"
  end

  test "a br and a prefixed xhtml element each start a new line" do
    text =
      ~s(<Text language="nob" xmlns:xhtml="http://www.w3.org/1999/xhtml">First<br/>Second <xhtml:b>third</xhtml:b></Text>)

    assert blurb(text) == "First\nSecond third"
  end

  test "plain text is unchanged" do
    assert blurb(~s(<Text language="nob">En medrivende roman.</Text>)) ==
             "En medrivende roman."
  end
end
