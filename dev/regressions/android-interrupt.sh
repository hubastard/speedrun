#!/usr/bin/env bash
# Issue #33: a run interrupted on Android puts the animation scales back and stops its agent;
# one killed outright (kill -9) leaves them for the next run to put back. On the device adb
# reaches (one only), from the repository's root:
#   dev/regressions/android-interrupt.sh [path/to/speedrun]
# The scales are set to 1 first and left at 1. Exits 1 if any check fails.
set -u
SR=${1:-./speedrun}
DIR=dev/regressions/android
FILE=/data/local/tmp/speedrun-scales
LOG=${RUNNER_TEMP:-/tmp}/speedrun-interrupt.log
fail=0

scales() { adb shell 'echo $(settings get global window_animation_scale) $(settings get global transition_animation_scale) $(settings get global animator_duration_scale)' | tr -d '\r'; }
set_scales() { adb shell "settings put global window_animation_scale $1; settings put global transition_animation_scale $1; settings put global animator_duration_scale $1"; }
agent() { adb shell 'pidof speedrun-agent || true' | tr -d '\r'; }
kept() { adb shell "cat $FILE 2>/dev/null || echo none" | tr -d '\r'; }
check() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$2', got '$3'"; fail=1; fi
}

# Starts the long flow in the background, and waits until it has set the scales to 0 and its
# agent runs.
start() {
  "$SR" test "$DIR/wait.yaml" > "$LOG" 2>&1 &
  pid=$!
  for _ in $(seq 120); do
    if [ "$(scales)" = "0 0 0" ] && [ -n "$(agent)" ]; then sleep 3; return 0; fi
    kill -0 "$pid" 2> /dev/null || break
    sleep 1
  done
  echo "FAIL the flow did not start (scales $(scales), agent '$(agent)'):"; cat "$LOG"
  kill -9 "$pid" 2> /dev/null; wait "$pid" 2> /dev/null
  return 1
}

for sig in INT TERM; do
  set_scales 1
  if start; then
    kill -"$sig" "$pid"
    for _ in $(seq 60); do kill -0 "$pid" 2> /dev/null || break; sleep 1; done
    if kill -0 "$pid" 2> /dev/null; then
      echo "FAIL SIG$sig: speedrun still running a minute after it"; kill -9 "$pid"; fail=1
    fi
    wait "$pid"; code=$?
    check "SIG$sig: exit code" 130 "$code"
    check "SIG$sig: animation scales put back" "1 1 1" "$(scales)"
    check "SIG$sig: agent stopped" "" "$(agent)"
    check "SIG$sig: kept scales deleted" none "$(kept)"
    [ "$code" = 130 ] || cat "$LOG"
  else
    fail=1
  fi
done

# kill -9: nothing runs, so the scales stay 0, and the next run puts back what this one found.
set_scales 1
if start; then
  kill -9 "$pid"; wait "$pid" 2> /dev/null
  check "kill -9: scales left at 0" "0 0 0" "$(scales)"
  check "kill -9: the scale set and the scales found are kept on the device" "0 1 1 1" "$(kept)"
  "$SR" test "$DIR/launch.yaml" > "$LOG" 2>&1; code=$?
  check "next run: passes" 0 "$code"
  check "next run: the first run's scales put back" "1 1 1" "$(scales)"
  check "next run: kept scales deleted" none "$(kept)"
  check "next run: agent stopped" "" "$(agent)"
  [ "$code" = 0 ] || cat "$LOG"
else
  fail=1
fi

# kill -9, then scales changed by hand before the next run: those are kept, not the record's.
set_scales 1
if start; then
  kill -9 "$pid"; wait "$pid" 2> /dev/null
  set_scales 0.5
  "$SR" test "$DIR/launch.yaml" > "$LOG" 2>&1; code=$?
  check "changed by hand after kill -9: next run passes" 0 "$code"
  check "changed by hand after kill -9: kept as changed" "0.5 0.5 0.5" "$(scales)"
  check "changed by hand after kill -9: kept scales deleted" none "$(kept)"
  [ "$code" = 0 ] || cat "$LOG"
else
  fail=1
fi

set_scales 1
exit $fail
