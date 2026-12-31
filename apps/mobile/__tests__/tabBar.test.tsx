import { StyleSheet, View } from 'react-native'
import { SafeAreaInsetsContext } from 'react-native-safe-area-context'
import { act, create, type ReactTestRenderer } from 'react-test-renderer'

import { TabBar } from '../src/ui/TabBar'

it.each([
  { bottom: 0, tappable: 24 },
  { bottom: 12, tappable: 12 },
  { bottom: 24, tappable: 0 },
  { bottom: 34, tappable: 0 },
])('keeps every tab above the $bottom-point system inset', ({ bottom, tappable }) => {
  const onSelect = jest.fn()
  let tree!: ReactTestRenderer
  act(() => {
    tree = create(
      <SafeAreaInsetsContext.Provider value={{ top: 0, right: 0, bottom, left: 0 }}>
        <TabBar active="tasks" onSelect={onSelect} badges={{ chat: { count: 3 } }} />
      </SafeAreaInsetsContext.Provider>,
    )
  })

  try {
    const bar = tree.root.findByType(View)
    // Only the row's own padding lies outside the three press targets.
    expect(StyleSheet.flatten(bar.props.style).paddingBottom ?? 0).toBe(bottom)
    const tabs = tree.root.findAll(
      (node) => node.props.accessibilityRole === 'tab' && typeof node.props.onPress === 'function',
      { deep: false },
    )
    expect(tabs).toHaveLength(3)
    for (const tab of tabs) {
      expect(StyleSheet.flatten(tab.props.style)).toMatchObject({ flex: 1, paddingTop: 10, paddingBottom: tappable })
      act(() => tab.props.onPress())
    }
    expect(onSelect.mock.calls).toEqual([['tasks'], ['chat'], ['papers']])
  } finally {
    act(() => tree.unmount())
  }
})
