defmodule Barkpark.PortableDoc.Render.BlockDepth do
  @moduledoc """
  A block past the depth limit becomes the notice (task-a6a57717506de979).

  A block at block depth `Validate.max_depth/0` (100) is replaced by
  `notice_block/0`: a paragraph holding the notice. A list item draws every
  child block in stored order, so a capped child shows the notice there as it
  does in any other container. js/packages/react (blocks/depth.ts,
  list-children.ts) and apps/mobile (model.ts, core-prose.tsx) still draw only
  list children and the notice; they follow separately.
  """

  alias Barkpark.PortableDoc.Render.Chrome

  @doc "The block that stands in for a block past the depth limit."
  @spec notice_block() :: map()
  def notice_block,
    do: %{"type" => "paragraph", "text" => Chrome.t("Nested too deep to show")}
end
