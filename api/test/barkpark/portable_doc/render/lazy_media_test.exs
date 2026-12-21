defmodule Barkpark.PortableDoc.Render.LazyMediaTest do
  @moduledoc """
  #22965: a long Paper must not fetch every video and image at load.

  The `:article` reader emits `preload="none"` on every `<video>` (the browser
  default is `metadata`, one request per video before any scroll) and
  `loading="lazy" decoding="async"` on every `<img>`. Email and default
  rendering stay byte-identical: mail clients ignore the hints and the email
  goldens are frozen.

  These assert the rendered HTML only. No browser runs here, so the live
  network-request count of a 150-video Paper is not measured by this suite.
  """
  use ExUnit.Case, async: true

  alias Barkpark.PortableDoc.Render

  @article %{style: :article}

  defp video(i, poster?) do
    base = %{"type" => "video", "src" => "https://media.test/clip-#{i}.mp4"}
    if poster?, do: Map.put(base, "poster", "https://media.test/clip-#{i}.jpg"), else: base
  end

  defp image(i),
    do: %{"type" => "image", "src" => "https://media.test/shot-#{i}.png", "alt" => "Shot #{i}"}

  defp count(html, needle), do: html |> String.split(needle) |> length() |> Kernel.-(1)

  describe "video" do
    test "an article video with a poster renders preload=\"none\"" do
      html = Render.render_block(video(1, true), @article)

      assert html =~
               ~s(<video controls playsinline preload="none" style="max-width:100%;border-radius:6px" poster="https://media.test/clip-1.jpg" src="https://media.test/clip-1.mp4">)
    end

    test "an article video without a poster also renders preload=\"none\"" do
      html = Render.render_block(video(2, false), @article)

      assert html =~
               ~s(<video controls playsinline preload="none" style="max-width:100%;border-radius:6px" src="https://media.test/clip-2.mp4">)
    end

    test "the email degrade has no <video> and stays unchanged" do
      html = Render.render_block(video(3, true), %{style: :email})
      refute html =~ "<video"
      refute html =~ "preload="
      refute html =~ "loading="
    end
  end

  describe "image" do
    test "an article image renders loading=\"lazy\" decoding=\"async\"" do
      html = Render.render_block(image(1), @article)

      assert html ==
               ~s(<img src="https://media.test/shot-1.png" alt="Shot 1" data-bp-lightboxable="true" loading="lazy" decoding="async" style="max-width:100%;height:auto">)
    end

    test "a figure's image child renders loading=\"lazy\" decoding=\"async\"" do
      html =
        Render.render_block(
          %{"type" => "figure", "caption" => "Cap", "child" => image(2)},
          @article
        )

      assert html =~
               ~s(<img src="https://media.test/shot-2.png" alt="Shot 2" data-bp-lightboxable="true" loading="lazy" decoding="async")

      assert html =~ "<figcaption"
    end

    test "email and default images carry no loading hints" do
      for opts <- [%{}, %{style: :email}] do
        html = Render.render_block(image(3), opts)
        refute html =~ "loading="
        refute html =~ "decoding="
      end
    end
  end

  describe "a synthetic 150-video Paper" do
    test "every video is preload=\"none\" and every image is lazy" do
      blocks =
        Enum.flat_map(1..150, fn i ->
          [
            %{
              "type" => "heading",
              "level" => 2,
              "content" => [%{"type" => "text", "value" => "Clip #{i}"}]
            },
            video(i, rem(i, 2) == 0),
            if(rem(i, 3) == 0,
              do: %{"type" => "figure", "caption" => "Still #{i}", "child" => image(i)},
              else: image(i)
            )
          ]
        end)

      html = Render.render_blocks(blocks, @article)

      assert count(html, "<video ") == 150
      assert count(html, ~s(preload="none")) == 150
      assert count(html, ~s(preload="metadata")) == 0
      assert count(html, ~s(preload="auto")) == 0

      assert count(html, "<img ") == 150
      assert count(html, ~s(loading="lazy")) == 150
      assert count(html, ~s(decoding="async")) == 150
      assert count(html, ~s(loading="eager")) == 0
    end
  end
end
