defmodule Barkpark.Content.PortableText.Html do
  @moduledoc """
  The spelling of the rich text editor's HTML (`Barkpark.Content.PortableText`):
  tags, attributes and references, read as a browser posts them and written as
  `PortableText.to_html/1` draws them (task-1d3ebe3d1a3d910a).

  A page posts the DOM's `innerHTML`, whose attribute values are in double
  quotes. Until 2025 a browser escaped only `&`, `"` and the no-break space in
  one; newer ones escape `<` and `>` too. Both are read as the same HTML.
  """

  # A tag ends at the first `>` outside a quoted attribute value. A browser
  # may post a `>` in a value as it is (its `innerHTML` escaped only `&`, `"`
  # and the no-break space there until 2025), so `[^>]*` cut such a tag short:
  # the object or link was lost and the rest of its attribute became text. A
  # quote that opens no whole value (`a="x>`) ends the tag as before.
  @token ~r/<(\/?)([a-zA-Z][a-zA-Z0-9]*)((?:[^>"'=]++|=\s*+(?:"[^"]*+"|'[^']*+')(?=[\s\/>])|["'=])*+)>|([^<]+)|(<)/

  # One attribute of a tag: its name, then a value in double quotes, in single
  # quotes or in none. Read in order, so a name inside a value is not one.
  @attribute ~r/([^\s"'=<>\/]++)(?:\s*+=\s*+(?:"([^"]*+)"|'([^']*+)'|([^\s>]++)))?+/

  # A value with a `<` as it is (`escape_raw_lt/1`).
  @raw_lt ~r/="[^"<]*+</

  # The names a browser posts for what `to_html/1` draws, in lower case.
  @names ~w(contenteditable data-file-name data-link-kind data-link-params data-new-tab
            data-pt-block data-pt-def data-pt-mark data-pt-object href)

  @doc """
  `html` with every `<` in an attribute value escaped, as `to_html/1` writes it:
  a block's HTML is compared with a stored one's.
  """
  @spec canonical(String.t()) :: String.t()
  def canonical(html), do: if(Regex.match?(@raw_lt, html), do: escape_raw_lt(html), else: html)

  defp escape_raw_lt(html) do
    Regex.replace(@token, html, fn
      whole, close, tag, attrs when tag != "" and attrs != "" ->
        if :binary.match(attrs, "<") == :nomatch,
          do: whole,
          else: "<#{close}#{tag}#{String.replace(attrs, "<", "&lt;")}>"

      whole, _close, _tag, _attrs ->
        whole
    end)
  end

  @doc """
  The tokens of `html` in order, `{parts, at, length}`. The parts are `[nil,
  "/" or "", tag, attributes]`, `[nil, "", "", "", text]` or, for a `<` that
  starts no tag, `[nil, "", "", "", "", "<"]`.
  """
  @spec tokens(String.t()) :: [{[String.t() | nil], non_neg_integer(), non_neg_integer()}]
  def tokens(html) do
    for [{at, len} | parts] <- Regex.scan(@token, html, return: :index),
        do: {token(html, parts), at, len}
  end

  defp token(html, [{c, cl}, {t, tl}, {a, al}]),
    do: [nil, binary_part(html, c, cl), binary_part(html, t, tl), binary_part(html, a, al)]

  defp token(html, [_, _, _, {at, len}]), do: [nil, "", "", "", binary_part(html, at, len)]
  defp token(_html, [_, _, _, _, _]), do: [nil, "", "", "", "", "<"]

  @doc """
  A tag's attributes in order, `{name, quoted?, value as written}`. Read once
  per tag, so a value that looks like an attribute (`?q=data-pt-def='x'`) is
  never read as one.
  """
  @spec attributes(String.t()) :: [{String.t(), boolean(), String.t() | nil}]
  def attributes(""), do: []

  def attributes(attrs) do
    for [_ | parts] <- Regex.scan(@attribute, attrs) do
      case parts do
        [name] -> {attr_name(name), false, nil}
        [name, dq] -> {attr_name(name), true, dq}
        [name, "", sq] -> {attr_name(name), true, sq}
        [name, "", "", bare] -> {attr_name(name), false, bare}
      end
    end
  end

  defp attr_name(name) when name in @names, do: name
  defp attr_name(name), do: String.downcase(name)

  @doc "The quoted value of an attribute, or nil. An empty one is nil too."
  @spec attr([tuple()], String.t()) :: String.t() | nil
  def attr(attrs, name) do
    case attr_present(attrs, name) do
      "" -> nil
      value -> value
    end
  end

  @doc """
  Like `attr/2`, but an attribute set to "" reads as "" and only a missing one
  as nil: an empty `data-link-params` clears the stored parameters.
  """
  @spec attr_present([tuple()], String.t()) :: String.t() | nil
  def attr_present(attrs, name) do
    case List.keyfind(attrs, name, 0) do
      {_name, true, value} -> decode(value)
      _ -> nil
    end
  end

  @doc """
  `{the object's JSON or nil, the span's attributes}`. An object's span as
  `to_html/1` draws it has no other attribute to look for, and a post can hold
  50,000 of them.
  """
  @spec object_span(String.t()) :: {String.t() | nil, [tuple()]}
  def object_span(~s( data-pt-object=") <> rest = attrs) do
    case :binary.split(rest, ~s(")) do
      [json, ~s( contenteditable="false")] when json != "" -> {decode(json), []}
      _ -> read_object_span(attrs)
    end
  end

  def object_span(attrs), do: read_object_span(attrs)

  defp read_object_span(attrs) do
    attrs = attributes(attrs)
    {attr(attrs, "data-pt-object"), attrs}
  end

  @doc "The text with its references read. Each starts with `&`: a text with none is as it is."
  @spec decode(String.t()) :: String.t()
  def decode(text) do
    if :binary.match(text, "&") == :nomatch, do: text, else: entities(text)
  end

  # One pass over the text's "&"s. As the replaces it stands for, in the
  # same order: an entity holds no "&", and "&amp;" is read last, so
  # "&amp;lt;" is "&lt;" (task-6a5c3e075299d4bc: eight passes over each
  # inline object's JSON were a fifth of a large post's save).
  defp entities(text) do
    [head | rest] = :binary.split(text, "&", [:global])
    IO.iodata_to_binary([head | Enum.map(rest, &entity/1)])
  end

  for {name, char} <- [
        {"nbsp;", "\u00A0"},
        {"#160;", "\u00A0"},
        {"#xA0;", "\u00A0"},
        {"#xa0;", "\u00A0"},
        {"lt;", "<"},
        {"gt;", ">"},
        {"quot;", "\""},
        {"#13;", "\r"},
        {"#39;", "'"},
        {"#x27;", "'"},
        {"amp;", "&"}
      ] do
    defp entity(unquote(name) <> rest), do: [unquote(char), rest]
  end

  defp entity(rest), do: ["&", rest]

  @doc """
  A block's HTML with the references a browser may write as the character read,
  so what it posts for a block is what `to_html/1` drew. `&lt;` and `&amp;`
  stay: as characters they would read as a tag or as another reference.
  """
  @spec plain(String.t()) :: String.t()
  def plain(html), do: html |> String.replace("&quot;", "\"") |> plain_references()

  defp plain_references(html) do
    if :binary.match(html, ["&nbsp;", "&gt;", "&#39;", "&#13;"]) == :nomatch do
      html
    else
      html
      |> String.replace("&nbsp;", "\u00A0")
      |> String.replace("&gt;", ">")
      |> String.replace("&#39;", "'")
      |> String.replace("&#13;", "\r")
    end
  end

  @doc """
  Words in the HTML. Text with none of the four characters is as it is: a
  50k-object block drew 200k replaces of nothing (task-6a5c3e075299d4bc).
  """
  @spec escape(String.t()) :: String.t()
  def escape(text) do
    if :binary.match(text, ["&", "<", ">", "\""]) == :nomatch, do: text, else: escaped(text)
  end

  @doc """
  A value in a double-quoted attribute, or the label of a box. A browser reads a
  carriage return in the HTML as a line feed, so it is written as a reference.
  """
  @spec value(String.t()) :: String.t()
  def value(text) do
    if :binary.match(text, ["&", "<", ">", "\"", "\r"]) == :nomatch,
      do: text,
      else: text |> escaped() |> String.replace("\r", "&#13;")
  end

  @doc """
  An attribute value (the object's JSON) through Phoenix.HTML's escaper, which
  also escapes `'`; `decode/1` reads every entity it emits back.
  """
  @spec attr_escape(String.t()) :: String.t()
  def attr_escape(text), do: text |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

  defp escaped(text) do
    text
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
  end
end
