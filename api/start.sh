#!/bin/bash
# Wrapper script for systemd — sources ASDF and env before starting Phoenix.
# systemd can't use ASDF shims directly because they need a shell env.
set -euo pipefail

export PATH="/root/.asdf/bin:/root/.asdf/shims:/usr/local/go/bin:$PATH"
if [ -f /root/.asdf/asdf.sh ]; then
  . /root/.asdf/asdf.sh
fi

cd "$(dirname "$0")"

# --- one-shot slot build root (start) ---
# The one-shot arms below (rotate-public-read, admin-token,
# agent-health-token, mix) are typed by hand or run by cp-ops, outside any
# unit, so nothing has loaded .slots/<slot>.env and MIX_BUILD_ROOT is unset.
# Mix then uses the default api/_build, which a slot box no longer builds:
# it stops on "Unchecked dependencies", or recompiles under the serving BEAM.
# On a slot box with MIX_BUILD_ROOT unset, load the ACTIVE slot's env (green,
# then blue, as cp-ops-revoke-stale-admin.remote.sh picks it) before .env, the
# order the slot unit uses. Refuse unless that slot was built from HEAD, so
# mix never rebuilds in the live folder (docs/ops/PROD_OPS.md §Operator
# one-shots). No .slots/, no active slot, or MIX_BUILD_ROOT already set: as
# before. The server arm (*) is untouched; its unit sets the env itself.
case "${1:-}" in
  rotate-public-read|admin-token|agent-health-token|mix)
    if [ -z "${MIX_BUILD_ROOT:-}" ] && [ -d ../.slots ]; then
      slot=""
      for s in green blue; do
        if [ "$(systemctl is-active "barkpark-slot@$s" 2>/dev/null)" = active ]; then
          slot="$s"
          break
        fi
      done
      if [ -n "$slot" ]; then
        head_sha="$(git -C .. rev-parse HEAD 2>/dev/null || true)"
        slot_sha="$(cat "../.slots/$slot.sha" 2>/dev/null || true)"
        if [ -z "$head_sha" ] || [ "$slot_sha" != "$head_sha" ]; then
          echo "REFUSED: slot build is not at HEAD; self-update first" >&2
          exit 1
        fi
        if [ ! -r "../.slots/$slot.env" ]; then
          echo "REFUSED: the active slot's env file is unreadable" >&2
          exit 1
        fi
        set -a
        # shellcheck disable=SC1090 # the active slot's env file, chosen above
        source "../.slots/$slot.env"
        set +a
        if [ -n "${MIX_BUILD_ROOT:-}" ]; then
          echo "start.sh: build root from the $slot slot" >&2
        fi
      fi
    fi
    ;;
esac
# --- one-shot slot build root (end) ---

if [ -f ../.env ]; then
  set -a
  source ../.env
  set +a
fi

# Blue/green slots (barkpark-slot@.service via deploy/instance-deploy.sh) pin
# their own listen port AFTER .env so two slots can serve side by side; .env
# stays the single source for everything else.
if [ -n "${BARKPARK_PORT_OVERRIDE:-}" ]; then
  export PORT="$BARKPARK_PORT_OVERRIDE"
fi

# --- name-encoding pin (start) ---
# Pin the VM's filename encoding mode instead of inheriting it from the host
# image; the slot unit (deploy/systemd/barkpark-slot@.service) pins the same
# value for the service, this arm covers a MANUAL `api/start.sh mix …` too.
# MEASURED on the live box: file:native_name_encoding() is utf8 only BY
# ACCIDENT — the slot unit carried no Environment= at all and LANG=en_US.UTF-8
# arrived from /etc/default/locale through systemd's MANAGER environment (read
# /proc/<MainPID>/environ; `systemctl show -p Environment` prints an empty
# Environment= that answers nothing, and neither .env nor .slots/<slot>.env
# mentions LANG). Replaying that environ under `env -i` returns utf8; stripping
# LANG returns latin1 from the same erl, with Elixir printing "the VM is running
# with native name encoding of latin1 which may cause Elixir to malfunction"
# (LANG=C is latin1 too). A fresh Hetzner image without /etc/default/locale
# therefore boots this code in latin1.
#
# WHAT THIS IS *NOT* FOR: it is not a staging fix. Site staging already works in
# BOTH name modes — the deployed stage/4 beams staged accented NFC (636166c3a9)
# and NFD (63616 5cc81) filenames byte-exactly on ext4 with LANG unset, because
# the extractor passes BINARY paths straight through and never reads a staged
# name back. This pins the MODE to protect the REST of the VM, which was never
# audited for latin1 sensitivity. Do not "revert the unnecessary locale line".
#
# MEASUREMENT TRAP: an Elixir readback of a staged filename measures the
# DECODER, not the disk — in utf8 mode :file.list_dir_all/1 returns decoded
# codepoint lists, U+0301 makes iolist_to_binary/1 RAISE, and Erlang's Darwin
# read path reports NFC for bytes that are genuinely NFD on disk. Read staged
# names with shell find/od, never from the VM.
#
# C.UTF-8 ships on Ubuntu 24.04 without a locale package. An operator value
# (unit, environment, or .env sourced above) WINS — this only fills a hole.
if [ -z "${LC_ALL:-}" ] && [ -z "${LANG:-}" ]; then
  export LANG=C.UTF-8
fi
# --- name-encoding pin (end) ---

export MIX_ENV=prod

case "${1:-}" in
  rotate-public-read)
    exec mix barkpark.rotate_public_read
    ;;
  admin-token)
    # Server-side admin token recovery: start.sh admin-token --label <l>
    # [--file <path>] [--force]. Prints only the id and the path.
    shift
    exec mix barkpark.admin_token "$@"
    ;;
  agent-health-token)
    # The on-box agent's health-only token (gh-36474): start.sh
    # agent-health-token [--file <path>]. Writes /etc/barkpark/agent.health.token
    # (0600) and prints only the id and the path.
    shift
    exec mix barkpark.agent_health_token "$@"
    ;;
  mix)
    shift
    exec mix "$@"
    ;;
  *)
    export PHX_SERVER=true
    exec mix phx.server
    ;;
esac
