export interface PostTextFields {
  body?: unknown
  excerpt?: unknown
  blocks?: unknown
}

// Studio projects free blocks into body. A Cloud text field named body
// keeps its value in the bound block, alongside the other post fields.
export function postText(post: PostTextFields, name: 'body' | 'excerpt'): string | undefined {
  const value = post[name]
  if (typeof value === 'string') return value
  if (!Array.isArray(post.blocks)) return undefined

  // Projection uses the last binding, including a cleared value.
  for (let i = post.blocks.length - 1; i >= 0; i--) {
    const block = post.blocks[i]
    if (block?.fieldName === name) {
      return block.type === 'field-text' && typeof block.value === 'string' ? block.value : undefined
    }
  }
  return undefined
}
