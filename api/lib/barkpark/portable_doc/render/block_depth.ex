defmodule Barkpark.PortableDoc.Render.BlockDepth do
  @moduledoc """
  A block past the depth limit becomes the notice (task-a6a57717506de979).

  A block at block depth `Validate.max_depth/0` (100) is replaced by
  `notice_block/0`: a paragraph holding the notice. A list item draws every
  block it holds, so the notice shows there like anywhere else, with no mark.
  js/packages/react (blocks/depth.ts, list-children.ts) and apps/mobile
  (model.ts, core-prose.tsx) still draw only a list item's list children and
  mark the notice with a module Symbol; that is separate work.
  """

  alias Barkpark.PortableDoc.Render.Chrome

  @doc "The block that stands in for a block past the depth limit."
  @spec notice_block() :: map()
  def notice_block, do: %{"type" => "paragraph", "text" => Chrome.t("Nested too deep to show")}
end
