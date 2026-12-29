# shellcheck shell=bash
# ask-before-deploy.sh: asks the runner once more, when this deploy has its turn.
#
# A deploy may wait half an hour for the content server's lock. deploy.yml copies
# this file there beside deploy/instance-deploy.sh and names it in BASH_ENV, so
# bash reads it before that script. It wraps `flock`: the first time the deploy
# lock (file descriptor 9) is taken, by whichever way, it prints the line below
# and waits for one word. The runner sees the line, reads the content server's
# pause in Cloud and answers. Only `go` goes on.
#
# FAILS CLOSED. Another word, no answer in two minutes, or a runner that is gone
# all end the script with exit 16, before it puts anything out. The lock is let go
# with it, so the next in the queue gets its turn.
#
# WHAT IT CANNOT UNDO. With `break_deploy_lock`, or when the script judges the holder
# of the lock stuck, that holder has been ended by the time this asks. Nothing new is
# put out then, but the deploy that was ended may be half done.
flock() {
  command flock "$@" || return
  [ "${!#}" = 9 ] || return 0
  unset -f flock
  echo "ask-before-deploy: the lock is taken, may this deploy go on?"
  local word=""
  IFS= read -r -t 120 word || true
  [ "$word" = go ] && return 0
  echo "ask-before-deploy: the answer was '${word:-none}', so nothing is put out"
  exit 16
}
# instance-deploy.sh starts itself again from a copy of its own. Only then may the
# name go away, so that no program it starts reads this file.
[ -z "${BARKPARK_DEPLOY_PRIVATE_COPY:-}" ] || unset BASH_ENV
