<!-- doc-tier: human -->
# tooling/chrome

The shared way to start Chrome from a harness. `process.mjs` launches Chrome in its own process group with a throwaway profile and cleans it up; `no-browser.mjs` (`assertBrowserAllowed`) refuses to start any browser on a machine marked no-browser; `failure-proof.mjs` (`proveChromeFailure`) checks that a failed run left no Chrome behind. Every browser rig imports these (studio-journey, search-smoke, paper-editor hosts, BarkUI build checks), and `cloud/priv/static/__preview__/chrome-process.test.mjs` fails if a new launcher skips the guard. `console-harness.yml` checks that the console copy (`cloud/priv/static/__preview__/chrome-process.mjs`) stays in sync with `process.mjs`. There is nothing to run here directly.
