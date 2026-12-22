defmodule Barkpark.Content.HtmlEntities do
  @moduledoc """
  The character references of HTML that a stored rich text is read with: the
  ones a keyboard or an old editor writes for letters and signs, and any
  numbered one. `PortableText.from_html/3` reads them, and `HtmlString` tells
  by them whether it read them all. A name that is not here is nil: it stays
  as written, and the text it stands in is not converted.
  """

  # U+00A0 to U+00FF, in order.
  @latin ~w(
    nbsp iexcl cent pound curren yen brvbar sect uml copy ordf laquo not shy reg macr
    deg plusmn sup2 sup3 acute micro para middot cedil sup1 ordm raquo frac14 frac12 frac34 iquest
    Agrave Aacute Acirc Atilde Auml Aring AElig Ccedil Egrave Eacute Ecirc Euml Igrave Iacute Icirc Iuml
    ETH Ntilde Ograve Oacute Ocirc Otilde Ouml times Oslash Ugrave Uacute Ucirc Uuml Yacute THORN szlig
    agrave aacute acirc atilde auml aring aelig ccedil egrave eacute ecirc euml igrave iacute icirc iuml
    eth ntilde ograve oacute ocirc otilde ouml divide oslash ugrave uacute ucirc uuml yacute thorn yuml
  )

  @other %{
    "amp" => ?&,
    "lt" => ?<,
    "gt" => ?>,
    "quot" => ?",
    "apos" => ?',
    "OElig" => 338,
    "oelig" => 339,
    "Scaron" => 352,
    "scaron" => 353,
    "Yuml" => 376,
    "ensp" => 8194,
    "emsp" => 8195,
    "thinsp" => 8201,
    "ndash" => 8211,
    "mdash" => 8212,
    "lsquo" => 8216,
    "rsquo" => 8217,
    "sbquo" => 8218,
    "ldquo" => 8220,
    "rdquo" => 8221,
    "bdquo" => 8222,
    "dagger" => 8224,
    "Dagger" => 8225,
    "bull" => 8226,
    "hellip" => 8230,
    "permil" => 8240,
    "prime" => 8242,
    "Prime" => 8243,
    "lsaquo" => 8249,
    "rsaquo" => 8250,
    "euro" => 8364,
    "trade" => 8482,
    "larr" => 8592,
    "uarr" => 8593,
    "rarr" => 8594,
    "darr" => 8595,
    "minus" => 8722,
    "ne" => 8800,
    "le" => 8804,
    "ge" => 8805
  }

  @named @latin
         |> Enum.with_index(0xA0)
         |> Map.new()
         |> Map.merge(@other)
         |> Map.new(fn {name, code} -> {name, <<code::utf8>>} end)

  # Those a browser reads without the closing `;` too.
  @open @latin ++ ~w(amp lt gt quot AMP LT GT QUOT COPY REG)

  @doc "Every name with its character."
  def named, do: @named

  @doc "The character `&name;` stands for, or nil when it is not one read here."
  @spec char(String.t()) :: String.t() | nil
  def char("#" <> number), do: numbered(number)
  def char(name), do: Map.get(@named, name)

  @doc "Whether a browser may read a reference at the start of `text`, which follows an `&` and holds no `;`."
  @spec open?(String.t()) :: boolean()
  def open?("#" <> _), do: true
  def open?(text), do: String.starts_with?(text, @open)

  defp numbered(<<x, hex::binary>>) when x in [?x, ?X], do: code(hex, 16)
  defp numbered(digits), do: code(digits, 10)

  # Not a control character, nor one of the numbers a browser reads as
  # another character (128 to 159).
  defp code(digits, base) do
    with true <- Regex.match?(~r/\A[0-9a-fA-F]{1,6}\z/, digits),
         {n, ""} <- Integer.parse(digits, base),
         true <-
           n in 32..126 or n in 0xA0..0xD7FF or n in 0xE000..0xFFFD or n in 0x10000..0x10FFFD do
      <<n::utf8>>
    else
      _ -> nil
    end
  end
end
