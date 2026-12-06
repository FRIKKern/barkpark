defmodule Barkpark.Plugins.OnixEdit.Export.ProductSupplyPriceTest do
  use ExUnit.Case, async: true

  alias Barkpark.Plugins.OnixEdit.Export
  alias Barkpark.Plugins.OnixEdit.Export.ProductSupply

  defp render_price(price) do
    %{
      "productSupplies" => [
        %{"supplyDetails" => [%{"supplier" => %{"supplierName" => "Acme"}, "prices" => [price]}]}
      ]
    }
    |> ProductSupply.build()
    |> XmlBuilder.generate(format: :none)
    |> IO.iodata_to_binary()
    |> then(&Regex.run(~r|<Price>.*</Price>|s, &1))
    |> List.first()
  end

  defp zero_vat_price do
    %{
      "priceType" => "02",
      "priceQualifier" => "05",
      "priceStatus" => "02",
      "priceAmount" => "349",
      "currencyCode" => "NOK",
      "taxRate" => %{"taxRateType" => "01", "taxRatePercent" => "0"}
    }
  end

  test "qualifier, status and a 0% tax rate are written in XSD order" do
    assert render_price(zero_vat_price()) ==
             "<Price><PriceType>02</PriceType><PriceQualifier>05</PriceQualifier>" <>
               "<PriceStatus>02</PriceStatus><PriceAmount>349</PriceAmount>" <>
               "<Tax><TaxType>01</TaxType><TaxRatePercent>0</TaxRatePercent></Tax>" <>
               "<CurrencyCode>NOK</CurrencyCode></Price>"
  end

  test "a price without the new fields renders as before" do
    assert render_price(%{"priceAmount" => "199"}) ==
             "<Price><PriceType>02</PriceType><PriceAmount>199</PriceAmount>" <>
               "<CurrencyCode>NOK</CurrencyCode></Price>"
  end

  test "a tax rate with no percent and no amount writes no Tax; TaxType defaults to 01" do
    refute render_price(%{"priceAmount" => "199", "taxRate" => %{"taxableAmount" => "199"}}) =~
             "<Tax>"

    assert render_price(%{"priceAmount" => "199", "taxRate" => %{"taxRatePercent" => 0}}) =~
             "<Tax><TaxType>01</TaxType><TaxRatePercent>0</TaxRatePercent></Tax>"

    amounts = %{"taxableAmount" => "200", "taxAmount" => "50"}

    assert render_price(%{"priceAmount" => "250", "taxRate" => amounts}) =~
             "<Tax><TaxType>01</TaxType><TaxableAmount>200</TaxableAmount>" <>
               "<TaxAmount>50</TaxAmount></Tax>"
  end

  test "an unknown price status refuses the export" do
    doc = %{
      "_publishedId" => "pp1",
      "productIdentifiers" => [%{"productIdType" => "15", "idValue" => "9788234567890"}],
      "productForm" => "BB",
      "titleDetails" => [
        %{
          "titleType" => "01",
          "titleElements" => [%{"titleElementLevel" => "01", "titleText" => "Momsfri bok"}]
        }
      ],
      "contributors" => [
        %{"contributorRole" => "A01", "personName" => %{"keyNames" => "Hamsun"}}
      ],
      "publishingDetail" => %{"publishers" => [%{"publisherName" => "Acme Pub"}]},
      "productSupplies" => [
        %{"supplyDetails" => [%{"prices" => [%{zero_vat_price() | "priceStatus" => "ZZ"}]}]}
      ]
    }

    assert {:error, {:invalid_code, %{"codelist" => "price_status"}}} = Export.to_iodata(doc)
  end
end
