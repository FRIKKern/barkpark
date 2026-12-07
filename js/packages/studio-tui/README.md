# @barkpark/studio-tui

**Barkpark Studio in a terminal, 1:1 with the web Studio.** The structure tool: the Content pane, a document list and the document editor, with the same words, order and states as the web. It is built on [tui](https://www.npmjs.com/package/tui) 0.2.1 and `@barkpark/tui-kit`. Today it runs on the Studio's own seed data (`--demo`), held in memory: no server, no token. Private and not published.

```sh
pnpm --filter @barkpark/studio-tui start   # the demo
pnpm --filter @barkpark/studio-tui test    # the usability walks
```

## Keys and mouse

| Key                    | Does                                                               |
| ---------------------- | ------------------------------------------------------------------ |
| Tab / Shift+Tab        | Next or previous pane or field                                     |
| ↑ ↓, ← →               | Move inside a pane or a chip group                                 |
| Enter                  | Open or act                                                        |
| Typing in a list       | Filters it (Esc clears)                                            |
| Esc                    | Back one step; never quits                                         |
| Ctrl+K                 | Search documents and run commands                                  |
| Ctrl+N                 | New post                                                           |
| Ctrl+Alt+P             | Publish                                                            |
| ? (F1 in a text field) | Every key for this place                                           |
| q                      | Quit, from the Content pane only; asks if a change is still saving |

- Everything that looks clickable is clickable: rows, chips, tabs, buttons, fields, the top bar, the ⋯ menus and pane titles.
- The wheel scrolls lists and the form, and a click outside a menu closes it.
- Changes autosave to the draft ("Saving…", then "Saved"). Delete asks first.

## Proof

`test/walk.test.ts` runs the eight jobs a new user does, each by keyboard alone and by mouse alone, at 120x40 and 80x24:

1. open a post
2. change its title
3. switch field group
4. publish
5. back to the list
6. search
7. new post
8. switch dataset

A hit-test checks that every visible control has a mouse target. Two fresh testers audited it as new users. The first found 3 of 8 jobs possible by keyboard and 0 of 8 by mouse; after the fixes, both found 8 of 8 both ways.

`src/blocks.ts` holds the app blocks the kit does not have yet: a list pane, chips, click targets, a trapped popup and a scroll area. They move into the kit as it grows.
