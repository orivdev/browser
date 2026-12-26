# Sourced by the scripts that keep the Mac busy, from bash or zsh. Does nothing in CI, where each
# job has a machine to itself.

# Runs the calling script alone: it waits for any other heavy Oriv job, from any checkout of this
# repository, then starts again holding the lock. Call it first, as `run_alone "$0" "$@"`.
# Scripts it calls run under the same lock, and macOS drops the lock however the script ends.
run_alone() {
  [[ "${CI:-false}" == true ]] && return 0
  if [[ -n "${ORIV_HEAVY_JOB:-}" ]]; then
    # The lock file also says what is running, for whoever waits.
    echo "$(basename "$1") in $PWD, since $(date +%H:%M)" > "$ORIV_HEAVY_JOB"
    return 0
  fi
  # Oriv Layer lines up heavy jobs from every project and agent on this Mac. Wait there first:
  # waiting for our own lock while holding a place in that line would hold up everyone else.
  # Layer runs the script anyway if its queue is broken, so remember that we already asked.
  # Ask from inside another script's job too: Layer doesn't wait twice, but it can pass the check
  # to another Mac.
  if [[ -z "${ORIV_ASKED_LAYER:-}" ]]; then
    local layer
    layer=$(command -v oriv-layer) || layer="$HOME/.local/bin/oriv-layer"
    if [[ -x "$layer" ]]; then
      export ORIV_ASKED_LAYER=1
      exec "$layer" run --fail-open --label "$(basename "$1")" -- "$@"
    fi
  fi
  local common lock
  common=$(git -C "$(dirname "$1")" rev-parse --path-format=absolute --git-common-dir) || return 1
  lock="$common/oriv-heavy-job.lock"
  if ! /usr/bin/lockf -k -s -t 0 "$lock" /usr/bin/true; then
    echo "Waiting for another heavy Oriv job to finish: $(cat "$lock" 2>/dev/null)" >&2
  fi
  export ORIV_HEAVY_JOB="$lock"
  exec /usr/bin/lockf -k "$lock" "$@"
}

# Deletes one folder of rebuildable build files once a release is out; each is over 400 MB. Takes
# only a folder under build/ in this checkout, never through a link. The release is already
# published, so a problem here is reported without failing it.
remove_build_files() {
  local folder="$1" part="$1"
  case "$folder" in
    build/release/DerivedData|build/iPhoneReleaseDerivedData) ;;
    *) echo "Kept $folder: not a release's build files." >&2; return 0 ;;
  esac
  [[ -e "$folder" || -L "$folder" ]] || return 0
  while [[ "$part" != . ]]; do
    [[ ! -L "$part" ]] || { echo "Kept $folder: $part is a link." >&2; return 0; }
    part=$(dirname "$part")
  done
  if rm -rf -- "$folder"; then echo "Deleted the build files in $folder."
  else echo "Couldn't delete all of $folder. The release itself is fine." >&2; fi
  return 0
}

# macOS turns cores off when the Mac is hot, and a simulator that has just started keeps them busy.
# Waits up to four minutes until every core is available and at least half of them are idle, three
# checks in a row because a starting simulator has short lulls, then goes on with a warning. Call it just before tests that depend on time.
wait_for_quiet_mac() {
  [[ "${CI:-false}" == true ]] && return 0
  local all now idle problem quiet=0 limit=$((SECONDS + ${ORIV_QUIET_WAIT:-240}))
  all=$(( (1 << $(sysctl -n hw.ncpu)) - 1 ))
  while :; do
    problem=''
    # Macs without this setting don't limit cores this way.
    now=$(sysctl -n kern.sched_recommended_cores 2>/dev/null) || now=$all
    # The load average trails by minutes, so measure what's idle now. top's first sample is since startup.
    idle=$(top -l 2 -s 3 -n 0 | awk '/^CPU usage/ {idle = $7} END {print int(idle)}')
    if (( now != all )); then
      problem="macOS is limiting this Mac to some of its cores (mask $now of $all), probably because of heat"
    elif (( idle < 50 )); then
      problem="this Mac is busy ($idle% idle)"
    fi
    if [[ -z "$problem" ]]; then
      quiet=$((quiet + 1))
      (( quiet < 3 )) || return 0
      continue
    fi
    quiet=0
    if (( SECONDS >= limit )); then
      echo "WARNING: $problem. Timings from this run are unreliable, and slow pages may fail tests." >&2
      return 0
    fi
    echo "Waiting: $problem." >&2
    sleep 10
  done
}
