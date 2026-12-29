import { act, create, type ReactTestInstance, type ReactTestRenderer } from 'react-test-renderer'

import { TasksScreen } from '../src/screens/TasksScreen'

jest.mock('../src/api/instance', () => ({
  makeInstanceClient: () => ({ listen: () => Object.assign([], { unsubscribe: jest.fn() }) }),
  fetchPrimeBrief: async () => ({
    inProgress: [
      { doc_id: 'a', title: 'First task' },
      { doc_id: 'b', title: 'Second task' },
    ],
    ready: [],
  }),
}))

// Use the real list, detail, navigation and inputs with two linked tasks.
jest.mock('../src/tasks/useTaskTriage', () => ({
  useTaskTriage: (_connection: unknown, docId: string) => ({
    state: {
      phase: 'ready',
      refreshing: false,
      worker: 'tester',
      detail: {
        doc: {
          docId,
          parentId: docId === 'b' ? 'a' : undefined,
          labels: [],
          claim: { worker: 'tester', epoch: 1 },
          criteria: [{ criterion: 'Check the result', met: false, attempts: [] }],
        },
        childCount: docId === 'a' ? 1 : 0,
        children: docId === 'a' ? [{ doc_id: 'b', title: 'Second task' }] : [],
      },
    },
    pulse: jest.fn(),
    stamp: jest.fn(),
  }),
}))

function textOf(node: ReactTestInstance | string): string {
  return typeof node === 'string' ? node : node.children.map(textOf).join('')
}

test('each task keeps its own pulse and criterion draft across links and the list', async () => {
  const connection = { projectUrl: 'https://example.test', dataset: 'test', token: 'test' }
  let tree!: ReactTestRenderer
  await act(async () => {
    tree = create(<TasksScreen connection={connection} />)
  })
  const input = () => tree.root.find((n) => typeof n.props.onChangeText === 'function').props
  const type = (text: string) => {
    act(() => {
      input().onChangeText(text)
    })
  }
  const press = (label: string) => {
    const button = tree.root.find(
      (n) => n.props.accessibilityRole === 'button' && textOf(n).includes(label),
    )
    act(() => {
      button.props.onPress()
    })
  }

  try {
    press('First task')
    type('First pulse')
    press('Second task')
    expect(input().value).toBe('')
    type('Second pulse')
    press('Parent')
    expect(input().value).toBe('First pulse')

    press('Mark met')
    type('First evidence')
    press('Second task')
    expect(input().value).toBe('Second pulse')
    press('Record miss')
    type('Second attempt')
    press('‹ Tasks')
    press('First task')
    expect(input().value).toBe('First evidence')
    press('Cancel')
    expect(input().value).toBe('First pulse')
    press('Second task')
    expect(input().value).toBe('Second attempt')
    press('Cancel')
    expect(input().value).toBe('Second pulse')
  } finally {
    await act(async () => tree.unmount())
  }
})
