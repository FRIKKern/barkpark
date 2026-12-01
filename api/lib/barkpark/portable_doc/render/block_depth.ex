defmodule Barkpark.PortableDoc.Render.BlockDepth do
  @moduledoc """
  A block past the depth limit becomes the notice (task-a6a57717506de979).

  A block at block depth `Validate.max_depth/0` (100) is replaced by
  `notice_block/0`: a paragraph holding the notice. A list item draws every
  block it holds, so the notice shows there like anywhere else. The notice
  block carries the atom key `:capped`, which JSON can't carry;
  js/packages/react (blocks/depth.ts, list-children.ts) and apps/mobile
  (model.ts, core-prose.tsx) still draw only list children plus a block marked
  that way, with a module Symbol.
  """

  alias Barkpark.PortableDoc.Render.Chrome

  @doc "The block that stands in for a block past the depth limit."
  @spec notice_block() :: map()
  def notice_block,
    do: %{:capped => true, "type" => "paragraph", "text" => Chrome.t("Nested too deep to show")}
end
