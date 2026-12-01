defmodule Barkpark.PortableDoc.Render.BlockDepth do
  @moduledoc """
  A block past the depth limit becomes the notice (task-a6a57717506de979).

  A block at block depth `Validate.max_depth/0` (100) is replaced by
  `notice_block/0`: a paragraph holding the notice. A list item draws every
  block under its text in stored order, so the notice shows there like any
  other paragraph. js/packages/react (blocks/depth.ts, list-children.ts) and
  apps/mobile (model.ts, core-prose.tsx) still draw only a list item's list
  children and keep the notice with a module Symbol mark.
  """

  alias Barkpark.PortableDoc.Render.Chrome

  @doc "The block that stands in for a block past the depth limit."
  @spec notice_block() :: map()
  def notice_block,
    do: %{"type" => "paragraph", "text" => Chrome.t("Nested too deep to show")}
end
