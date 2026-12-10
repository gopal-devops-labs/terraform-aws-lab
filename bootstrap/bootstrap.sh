#!/bin/bash
# Runs both one-time bootstrap scripts in the right order, as one step:
#
#   setup:    1. state storage   (state-storage.sh)         - writes envs/dev/backend.hcl
#             2. pipeline access (pipeline-identity.sh)     - reads envs/dev/backend.hcl
#   cleanup:  the reverse order
#             1. pipeline access - the role that can write the state goes first
#             2. state storage   - refused while the state still tracks resources
#
# How it avoids leaving things half-done:
#   - every check of BOTH scripts runs before anything is changed, and you confirm once
#   - a lock stops two bootstrap runs at the same time
#   - if a step still fails, it says which steps finished; both scripts are safe to run
#     again, so rerunning the same command picks up where it stopped
#
# Usage: ./bootstrap/bootstrap.sh {setup|cleanup} [region]
#   region  us-east-1, us-east-2 or us-west-2 (default: us-east-2)
# Sign in first: aws login --profile tflab && export AWS_PROFILE=tflab
# The pipeline is set up for the dev environment only (envs/dev).
# Set BOOTSTRAP_ASSUME_YES=1 to skip the confirmation (for example in automation).
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
STORAGE="$SCRIPT_DIR/state-storage.sh"
PIPELINE="$SCRIPT_DIR/pipeline-identity.sh"
ENV=dev
LOCK_DIR="${TMPDIR:-/tmp}/terraform-aws-lab-bootstrap.lock"

PHASE=""          # "checks" or "changes": what the exit message says
CURRENT_STEP=""
DONE_STEPS=""

usage() {
  echo "Usage: $0 {setup|cleanup} [us-east-1|us-east-2|us-west-2]" >&2
  exit 1
}

die() {
  echo "ERROR: $*" >&2
  exit 1
}

confirm() {
  if [[ "${BOOTSTRAP_ASSUME_YES:-}" == 1 ]]; then
    echo "$1 [y/N] y (BOOTSTRAP_ASSUME_YES=1)"
    return
  fi
  local answer=""
  read -r -p "$1 [y/N] " answer || true
  [[ "$answer" =~ ^[Yy]$ ]] || { PHASE=""; echo "Aborted: nothing was changed"; exit 1; }
}

# One run at a time. mkdir is atomic, so two runs can't both get the lock.
acquire_lock() {
  if ! mkdir "$LOCK_DIR" 2>/dev/null; then
    local pid
    pid=$(cat "$LOCK_DIR/pid" 2>/dev/null || true)
    if [[ -n "$pid" ]] && ! kill -0 "$pid" 2>/dev/null; then
      echo "Removing a stale lock left by process $pid, which is no longer running"
      rm -rf "$LOCK_DIR"
      mkdir "$LOCK_DIR" || die "Could not take the lock $LOCK_DIR"
    else
      die "Another bootstrap run is in progress (process ${pid:-unknown}). If it isn't, remove the lock: rm -rf $LOCK_DIR"
    fi
  fi
  echo $$ > "$LOCK_DIR/pid"
  trap on_exit EXIT
  trap 'exit 130' INT TERM   # Ctrl-C still runs on_exit
}

# Releases the lock and, on failure, says exactly where things stand
on_exit() {
  local rc=$?
  rm -rf "$LOCK_DIR"
  (( rc == 0 )) && return
  echo >&2
  if [[ "$PHASE" == "checks" ]]; then
    echo "Stopped during the checks: nothing was changed." >&2
  elif [[ "$PHASE" == "changes" ]]; then
    echo "FAILED during: ${CURRENT_STEP:-unknown step}" >&2
    echo "Finished before that: ${DONE_STEPS:-none}" >&2
    echo "Fix the error above, then run the same command again: $0 $CMD $LOCATION" >&2
    echo "Both scripts are safe to rerun; finished steps are reused or skipped." >&2
  fi
}

# Runs a script and puts a tag in front of every line it prints (its errors too),
# so you can see which step said what, e.g. "[2/2 storage] Deleted bucket ..."
# pipefail (set above) keeps the script's exit code, so a failure still stops the run.
tagged() {
  local tag=$1
  shift
  "$@" 2>&1 | sed "s|^|[$tag] |"
}

# Runs one step of the changes phase, remembering what finished for the failure report
run_step() {
  local tag=$1 label=$2
  shift 2
  CURRENT_STEP="$tag ($label)"
  echo
  echo "=== Step $tag: $label ==="
  tagged "$tag" "$@"
  DONE_STEPS="${DONE_STEPS:+$DONE_STEPS; }$CURRENT_STEP"
  CURRENT_STEP=""
}

do_setup() {
  PHASE=checks
  echo "=== Checks (nothing is changed yet) ==="
  tagged "1/2 storage" "$STORAGE" check-setup "$LOCATION" "$ENV"
  tagged "2/2 pipeline" "$PIPELINE" check-setup

  echo
  echo "Setup will:"
  echo "  1/2 storage:  create or update the state storage for '$ENV' in $LOCATION, and write envs/$ENV/backend.hcl"
  echo "  2/2 pipeline: create or update the pipeline's OIDC provider, IAM role and the GitHub secrets"
  confirm "Go ahead?"

  PHASE=changes
  export BOOTSTRAP_ASSUME_YES=1   # you've confirmed once; the scripts don't ask again
  run_step "1/2 storage" "state storage" "$STORAGE" setup "$LOCATION" "$ENV"
  run_step "2/2 pipeline" "pipeline identity and GitHub secrets" "$PIPELINE" setup

  echo
  echo "Bootstrap setup finished. Next:"
  echo "  cd envs/$ENV && terraform init -backend-config=backend.hcl"
}

do_cleanup() {
  PHASE=checks
  echo "=== Checks (nothing is changed yet) ==="
  tagged "1/2 pipeline" "$PIPELINE" check-cleanup
  tagged "2/2 storage" "$STORAGE" check-cleanup "$LOCATION" "$ENV"   # stops here if the state still tracks resources

  echo
  echo "Cleanup will:"
  echo "  1/2 pipeline: delete the pipeline's IAM role (and its OIDC provider if unused) and the GitHub secrets and variables"
  echo "  2/2 storage:  delete the state storage for '$ENV' (every state file and old version) and envs/$ENV/backend.hcl"
  confirm "Go ahead? This can't be undone."

  PHASE=changes
  export BOOTSTRAP_ASSUME_YES=1
  run_step "1/2 pipeline" "pipeline identity and GitHub secrets" "$PIPELINE" cleanup
  run_step "2/2 storage" "state storage" "$STORAGE" cleanup "$LOCATION" "$ENV"

  echo
  echo "Bootstrap cleanup finished."
}

CMD=${1:-}
LOCATION=${2:-us-east-2}
case "$CMD" in
  setup|cleanup) ;;
  *) usage ;;
esac
[[ -x "$STORAGE" && -x "$PIPELINE" ]] || die "Both scripts must exist and be executable in $SCRIPT_DIR"

acquire_lock
case "$CMD" in
  setup)   do_setup ;;
  cleanup) do_cleanup ;;
esac
