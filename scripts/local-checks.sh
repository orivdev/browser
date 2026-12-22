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
  local common lock
  common=$(git -C "$(dirname "$1")" rev-parse --path-format=absolute --git-common-dir) || return 1
  lock="$common/oriv-heavy-job.lock"
  if ! /usr/bin/lockf -k -s -t 0 "$lock" /usr/bin/true; then
    echo "Waiting for another heavy Oriv job to finish: $(cat "$lock" 2>/dev/null)" >&2
  fi
  export ORIV_HEAVY_JOB="$lock"
  exec /usr/bin/lockf -k "$lock" "$@"
}

# macOS turns cores off when the Mac is hot, and a simulator that has just started keeps them busy.
# Waits up to three minutes for all the cores and for the load to drop below one job per core, then
# goes on with a warning. Call it just before tests that depend on time.
wait_for_quiet_mac() {
  [[ "${CI:-false}" == true ]] && return 0
  local count all now load problem limit=$((SECONDS + ${ORIV_QUIET_WAIT:-180}))
  count=$(sysctl -n hw.ncpu)
  all=$(( (1 << count) - 1 ))
  while :; do
    problem=''
    # Macs without this setting don't limit cores this way.
    now=$(sysctl -n kern.sched_recommended_cores 2>/dev/null) || now=$all
    load=$(sysctl -n vm.loadavg | awk '{print int($2)}')
    if (( now != all )); then
      problem="macOS is limiting this Mac to some of its cores (mask $now of $all), probably because of heat"
    elif (( load >= count )); then
      problem="this Mac is busy (load $load on $count cores)"
    fi
    [[ -n "$problem" ]] || return 0
    if (( SECONDS >= limit )); then
      echo "WARNING: $problem. Timings from this run are unreliable, and slow pages may fail tests." >&2
      return 0
    fi
    echo "Waiting: $problem." >&2
    sleep 15
  done
}
