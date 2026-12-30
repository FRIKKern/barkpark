import { act, create, type ReactTestInstance, type ReactTestRenderer } from 'react-test-renderer'

import { TasksScreen } from '../src/screens/TasksScreen'

jest.mock('../src/api/instance', () => ({
  makeInstanceClient: () => ({ listen: () => Object.assign([], { unsubscribe: jest.fn() }) }),
  fetchPrimeBrief: async () => ({
    inProgress: [
      { doc_id: 'drafts.a', title: 'First task' },
      { doc_id: 'b', title: 'Second task' },
    ],
    ready: [],
  }),
}))

const mockStamp = jest.fn(() => true)
let mockCriteria: string[]

beforeEach(() => {
  mockCriteria = ['Check the result']
  mockStamp.mockClear()
})

// Use the real list, detail, navigation and inputs with two linked tasks.
jest.mock('../src/tasks/useTaskTriage', () => ({
  useTaskTriage: (_connection: unknown, docId: string) => ({
    state: {
      phase: 'ready',
      refreshing: false,
      worker: 'tester',
      detail: {
        doc: {
          docId: docId === 'a' ? 'drafts.a' : docId,
          parentId: docId === 'b' ? 'a' : undefined,
          labels: [],
          claim: { worker: 'tester', epoch: 1 },
          criteria: mockCriteria.map((criterion) => ({ criterion, met: false, attempts: [] })),
        },
        childCount: docId === 'b' ? 0 : 1,
        children: docId === 'b' ? [] : [{ doc_id: 'b', title: 'Second task' }],
      },
    },
    pulse: jest.fn(),
    stamp: mockStamp,
  }),
}))

function textOf(node: ReactTestInstance | string): string {
  return typeof node === 'string' ? node : node.children.map(textOf).join('')
}

async function renderTasks() {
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
  const button = (label: string) =>
    tree.root.find((n) => n.props.accessibilityRole === 'button' && textOf(n).includes(label))
  const press = (label: string) => {
    act(() => {
      button(label).props.onPress()
    })
  }
  return { tree, input, type, button, press }
}

test('each task keeps its own pulse and criterion draft across links and the list', async () => {
  const { tree, input, type, press } = await renderTasks()
  try {
    press('First task')
    type('First pulse')
    press('Second task')
    expect(input().value).toBe('')
    type('Second pulse')
    // The list opened drafts.a, but Parent opens a.
    press('Parent')
    expect(input().value).toBe('First pulse')

    // The last keystroke and the tap can arrive before the next render.
    act(() => {
      input().onChangeText('First pulse!')
      press('Mark met')
    })
    type('First evidence')
    press('Second task')
    expect(input().value).toBe('Second pulse')
    press('Record miss')
    type('Second attempt')
    press('‹ Tasks')
    press('First task')
    expect(input().value).toBe('First evidence')
    press('Cancel')
    expect(input().value).toBe('First pulse!')
    press('Second task')
    expect(input().value).toBe('Second attempt')
    press('Cancel')
    expect(input().value).toBe('Second pulse')

    // A send tap clears the field without waiting for confirmation.
    press('Parent')
    expect(input().value).toBe('First pulse!')
    press('Mark met')
    type('New evidence')
    press('Stamp met')
    expect(input().value).toBe('First pulse!')
    press('Pulse')
    press('‹ Tasks')
    press('First task')
    expect(input().value).toBe('')
  } finally {
    await act(async () => tree.unmount())
  }
})

test('evidence follows the original wording only when exactly one criterion matches', async () => {
  const { tree, input, type, button, press } = await renderTasks()
  try {
    press('First task')
    press('Mark met')
    type('Checked on mobile')

    for (const rows of [['New criterion'], ['Check the result', 'Check the result']]) {
      press('‹ Tasks')
      mockCriteria = rows
      press('First task')
      expect(textOf(tree.root)).toContain('Check the result')
      expect(button('Stamp met').props.disabled).toBe(true)
      // Even a direct call to the disabled button must leave the note intact.
      press('Stamp met')
      expect(mockStamp).not.toHaveBeenCalled()
      expect(input().value).toBe('Checked on mobile')
    }

    press('‹ Tasks')
    mockCriteria = ['New criterion', 'Check the result']
    press('First task')
    expect(button('Stamp met').props.disabled).toBe(false)
    press('Stamp met')
    expect(mockStamp).toHaveBeenCalledWith(1, true, 'Checked on mobile')
    expect(input().value).toBe('')
  } finally {
    await act(async () => tree.unmount())
  }
})
