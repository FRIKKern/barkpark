defmodule Barkpark.Plugins.OnixEdit.ImporterTitleTest do
  use ExUnit.Case, async: true

  @moduledoc """
  ONIX 3.0 lets a `<TitleElement>` carry `<TitlePrefix>` (or `<NoPrefix/>`)
  plus `<TitleWithoutPrefix>` instead of `<TitleText>`. The importer joins
  them into `titleText`, so such a book still imports with its title.
  """

  alias Barkpark.Plugins.OnixEdit.Importer

  defp xml(title_element_body) do
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <ONIXMessage>
      <Product>
        <RecordReference>title-test-1</RecordReference>
        <NotificationType>03</NotificationType>
        <DescriptiveDetail>
          <ProductForm>BC</ProductForm>
          <TitleDetail>
            <TitleType>01</TitleType>
            <TitleElement>
              <TitleElementLevel>01</TitleElementLevel>
              #{title_element_body}
            </TitleElement>
          </TitleDetail>
        </DescriptiveDetail>
      </Product>
    </ONIXMessage>
    """
  end

  defp first_element(product) do
    [td | _] = product["titleDetails"]
    [te | _] = td["titleElements"]
    te
  end

  test "TitlePrefix plus TitleWithoutPrefix gives the joined title" do
    {:ok, [product]} =
      Importer.parse(
        xml("<TitlePrefix>The</TitlePrefix><TitleWithoutPrefix>Hobbit</TitleWithoutPrefix>")
      )

    assert first_element(product)["titleText"] == "The Hobbit"
    assert Importer.title_for(product) == "The Hobbit"
  end

  test "NoPrefix plus TitleWithoutPrefix gives the title alone" do
    {:ok, [product]} =
      Importer.parse(xml("<NoPrefix/><TitleWithoutPrefix>Hobbit</TitleWithoutPrefix>"))

    assert first_element(product)["titleText"] == "Hobbit"
    assert Importer.title_for(product) == "Hobbit"
  end

  test "a plain TitleText is unchanged" do
    {:ok, [product]} =
      Importer.parse(xml("<TitleText>The Hobbit</TitleText><Subtitle>There and Back</Subtitle>"))

    te = first_element(product)
    assert te["titleText"] == "The Hobbit"
    assert te["subtitle"] == "There and Back"
    assert Importer.title_for(product) == "The Hobbit"
  end
end
