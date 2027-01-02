import { act, create, type ReactTestInstance, type ReactTestRenderer } from 'react-test-renderer'

import { fetchPrimeBrief, type InstanceConnection } from '../src/api/instance'
import { TasksScreen } from '../src/screens/TasksScreen'

jest.mock('../src/api/instance', () => ({
  fetchPrimeBrief: jest.fn(),
  makeInstanceClient: () => ({
    // An iterator that ends while the board is mounted pauses live updates.
    listen: () => ({
      [Symbol.asyncIterator]: () => ({ next: async () => ({ done: true }) }),
      unsubscribe: jest.fn(),
    }),
  }),
}))
jest.mock('../src/screens/TaskDetailScreen', () => ({ TaskDetailScreen: () => null }))

const conn: InstanceConnection = {
  projectUrl: 'https://bp.example',
  token: 'tkn',
  dataset: 'production',
}

function textOf(node: ReactTestInstance | string): string {
  return typeof node === 'string' ? node : node.children.map(textOf).join('')
}

test('an empty board keeps the paused notice, tap to refresh and pull to refresh', async () => {
  jest.useFakeTimers()
  const prime = fetchPrimeBrief as jest.Mock
  prime.mockResolvedValue({ inProgress: [], ready: [] })
  let tree!: ReactTestRenderer
  try {
    await act(async () => {
      tree = create(<TasksScreen connection={conn} />)
    })
    expect(textOf(tree.root)).toContain('No open work right now.')
    expect(textOf(tree.root)).toContain('Refresh')
    const banner = tree.root.find(
      (node) => typeof node.props.onPress === 'function' && textOf(node).includes('Live updates paused'),
    )
    await act(async () => {
      banner.props.onPress()
    })
    expect(prime).toHaveBeenCalledTimes(2)

    prime.mockResolvedValue({ inProgress: [], ready: [{ doc_id: 'a', title: 'New task' }] })
    await act(async () => {
      tree.root.findByProps({ refreshing: false }).props.onRefresh()
    })
    expect(prime).toHaveBeenCalledTimes(3)
    expect(textOf(tree.root)).toContain('New task')
    expect(textOf(tree.root)).not.toContain('No open work right now.')
  } finally {
    await act(async () => tree?.unmount())
    jest.clearAllTimers()
    jest.useRealTimers()
  }
})
