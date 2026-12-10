defmodule Barkpark.Plugins.Barkifact.Skeleton do
  @moduledoc """
  The skeleton a stored page fragment is served in, and the BarkUI base sheet
  it links (`_bark/barkui.css` beside the page's own files).
  """

  # The shell posts `{type: "barkpark:theme", theme}` on load and on change.
  @theme_listener ~S"""
  (function(){var d=document.documentElement;addEventListener("message",function(e){var t=e.data&&e.data.type==="barkpark:theme"&&e.data.theme;if(e.source===parent&&(t==="light"||t==="dark")){d.dataset.theme=t;d.style.colorScheme=t}})})();
  """

  # The BarkUI base sheet: the neutral skin's `--bark-*` tokens (the first
  # block of core's generated `priv/barkui/tokens.css`, each colour a
  # light-dark() pair), cut at compile time, plus a small reset.
  @tokens_path Path.expand("../../../barkui/tokens.css", __DIR__)
  @external_resource @tokens_path
  @barkui (case File.read(@tokens_path) do
             {:ok, css} ->
               block =
                 case Regex.run(~r/:root,?[^{]*\{[^}]*\}/s, css) do
                   [b] -> b
                   _ -> ""
                 end

               block <>
                 "\n:root{color-scheme:light dark}\n" <>
                 ":root[data-theme=light]{color-scheme:light}:root[data-theme=dark]{color-scheme:dark}\n" <>
                 "*,*::before,*::after{box-sizing:border-box}\n" <>
                 "body{margin:0;font:16px/1.5 system-ui,-apple-system,\"Segoe UI\",sans-serif;" <>
                 "background:var(--bark-base-background);color:var(--bark-base-foreground)}\n" <>
                 "a{color:inherit}\n"

             _ ->
               ""
           end)

  @doc "The BarkUI base sheet served at `_bark/barkui.css`."
  def barkui_css, do: @barkui

  @doc """
  Wrap a page fragment in the skeleton: doctype, charset, viewport, the BarkUI
  base sheet and the theme listener. A full document (`<!doctype` or `<html`
  first) is served as written. `<meta name="bark:barkui" content="off">`
  leaves the sheet out.
  """
  def wrap(html) when is_binary(html) do
    head = html |> String.trim_leading() |> String.slice(0, 16) |> String.downcase()

    if String.starts_with?(head, "<!doctype") or String.starts_with?(head, "<html") do
      html
    else
      sheet =
        if html =~ ~r/<meta\s+name=["']bark:barkui["']\s+content=["']off["']/i,
          do: "",
          else: ~s(<link rel="stylesheet" href="_bark/barkui.css">\n)

      """
      <!doctype html>
      <html lang="en"><head><meta charset="utf-8">
      <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
      #{sheet}<script>#{String.trim(@theme_listener)}</script>
      </head>
      <body>
      #{html}
      </body></html>
      """
    end
  end
end
