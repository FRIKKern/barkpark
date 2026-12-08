#!/usr/bin/env bash
# Entry point used by the bp-graph-drift workflow.
set -euo pipefail
cd -P "$(dirname "$0")/.."

case "${1:-}" in
  "") exec node design/bp-graph-copies.mjs ;;
  --selftest) exec node --test design/bp-graph-mirror-census.test.mjs ;;
  *) echo "check-bp-graph-drift: unknown argument '$1' (expected nothing or --selftest)" >&2; exit 2 ;;
esac
