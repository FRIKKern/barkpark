<!-- doc-tier: human | canonical-for: mobile-app | budget: 700tok -->
# apps/mobile

Barkpark's phone app for iOS and Android, built with Expo and React Native. You
sign in to Barkpark Cloud and pick a Barkpark, then get three tabs: Tasks, Chat
and Papers. If the app has no token for that Barkpark, paste one, or pair: the
phone shows a code that you enter in Studio. Papers render natively from
PortableDoc; only Mermaid diagrams use a WebView.

## Run

The app is a member of the root pnpm workspace and uses the built `dist/` of
`@barkpark/core` and `@barkpark/react`, so build both first, core before react.
CI uses Node 22 and pnpm 9; pnpm 12 ignores the `pnpm.overrides` in the root
`package.json`. From the repo root:

```
pnpm install
pnpm --filter @barkpark/core build
pnpm --filter @barkpark/react build
cd apps/mobile
pnpm ios       # or pnpm android: builds and installs the native app
pnpm start     # Expo dev server only, once the app is installed
```

`ios/` and `android/` are generated and never committed. Expo Go lacks the
native storage modules, so there the app falls back to memory-only storage.

## Tests

After the install and builds above, from this folder:

```
pnpm typecheck && pnpm lint && pnpm test
```

Jest also reads files outside this folder, so a change there can break a suite here:

- `internal/pdrender/`: `testdata/` (chat frames, tool rows, block goldens) and `sheet.go`
- `api/test/support/fixtures/`: `pd-parity/`, `nested-list-carriers.json`, `chat_context_band_vocabulary.json`
- `api/priv/portable_doc/` and `api/priv/portable_doc_app_packs/`: conformance rules, render shapes and goldens
- `js/packages/react/src/`: the block registry, the field and embed blocks and `blocks/sheet.ts`
- `web/__tests__/fixtures/engine-errors.json`: Sheets error names
- `design/status-manifest.json` and `tooling/webview-spike/assets/capstone.json`

## Proof tools

`scripts/` holds two tools, run by hand, that check the PortableDoc renderers
in an Android release build:

- `gen-crown-paper.mjs` prints a paper with one section per fixture in
  `pd-parity/`. Its header shows how to publish it with `bp`.
- `crown-oracle.py` drives the installed app over `adb`, scrolls through that
  paper and fails if any block shows as unsupported. Set `ADB` if `adb` is not
  at the script's default path.

## CI gate

`.github/workflows/mobile.yml` runs typecheck, lint and jest when this folder,
the root `pnpm-workspace.yaml`, the workflow itself or most of the files listed
above change. It does not watch `internal/pdrender/sheet.go`,
`api/priv/portable_doc_app_packs/`, `chat_context_band_vocabulary.json`,
`status-manifest.json` or `capstone.json`. It is not a required check.
