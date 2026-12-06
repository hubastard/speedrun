#!/usr/bin/env bash
# Issue #29: openLink with a space, and with am start arguments after the link, on Speedrun
# Bench (installed). On the device adb reaches, from the repository's root:
#   dev/regressions/android-open-link.sh [path/to/speedrun]
set -u
SR=${1:-./speedrun}
adb logcat -c
"$SR" test dev/regressions/android/open-link.yaml; code=$?
# The activity manager logs each start with its intent: "START u0 {act=... dat=... flg=...}".
starts=$(adb logcat -d -s ActivityTaskManager:I | grep "START u0 {act=android.intent.action.VIEW" | tr -d '\r')
echo "$starts"
fail=0
[ "$code" = 0 ] || { echo "FAIL the flow failed"; fail=1; }
if echo "$starts" | grep "speedrunbench" | grep -q "flg=0x10008000"; then
  echo "ok   the link's -f 0x10008000 reached am start"
else
  echo "FAIL no VIEW start with flg=0x10008000"; fail=1
fi
exit $fail
