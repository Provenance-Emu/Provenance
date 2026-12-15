# Measuring one build

Run this once per build, candidate first, under an outer limit: `timeout -s TERM 15m bash measure.sh` (on macOS, `gtimeout` from coreutils, and `gdate` for `date +%s%N`). Keep it under `.verify/perf/<run-id>/`, not in the repository.

```bash
set -u
RUN=perf-20261204-2130; WHICH=candidate          # or baseline, candidate-rerun
OUT=".verify/perf/$RUN/$WHICH"; mkdir -p "$OUT"
INTENT="revstack /perf $RUN: measure the $WHICH build"
APP=<app-id>; BUILD=<build id>; PERF_PID=; NET_PID=

revyl device start --platform ios --app-id "$APP" --build-version-id "$BUILD" \
  --device-model "iPhone 16" --os-version "iOS 18.5" \
  --timeout 300 --no-open --json --intent "$INTENT" > "$OUT/start.json" 2> "$OUT/start.err"
SID=$(jq -r '.session_id // empty' "$OUT/start.json")
[ -n "$SID" ] || { echo "start failed" > "$OUT/inconclusive"; exit 0; }
cleanup() {
  [ -n "$PERF_PID" ] && kill "$PERF_PID" 2>/dev/null
  [ -n "$NET_PID" ] && kill "$NET_PID" 2>/dev/null
  revyl device stop --session-id "$SID" --wait --json --intent "$INTENT" > "$OUT/stop.json" 2>&1
  true
}
trap cleanup EXIT
trap 'exit 143' TERM INT

for i in 1 2 3 4 5; do
  t0=$(date +%s%N)
  revyl device kill-app --session-id "$SID" --json --intent "$INTENT" > "$OUT/kill-$i.json" 2>&1
  t1=$(date +%s%N)
  revyl device launch --session-id "$SID" --json --intent "$INTENT" > "$OUT/launch-$i.json" 2> "$OUT/launch-$i.err"
  t2=$(date +%s%N)
  echo "$(( (t1 - t0) / 1000000 )) $(( (t2 - t1) / 1000000 ))" > "$OUT/launch-$i.ms"   # kill ms, launch ms
done

revyl device perf --session-id "$SID" --interval 1s --json --intent "$INTENT" > "$OUT/perf.jsonl" 2> "$OUT/perf.err" & PERF_PID=$!
revyl device requests --session-id "$SID" --interval 2s --json --intent "$INTENT" > "$OUT/requests.jsonl" 2> "$OUT/requests.err" & NET_PID=$!

n=0
step() {  # step <instruction|validation> "<text>"
  n=$((n+1)); local f; f=$(printf '%s/%02d-%s' "$OUT" "$n" "$1")
  revyl device "$1" "$2" --session-id "$SID" --json --intent "$INTENT" > "$f.json" 2> "$f.err"
  revyl device screenshot --session-id "$SID" --out "$f.png" --json --intent "$INTENT" > /dev/null
}
step validation "The home screen is visible."
step instruction "Open the catalog, scroll to the bottom and back to the top. If there is no catalog, do nothing."
step validation "The catalog list is visible with product names and prices."
for _ in 1 2; do   # 10 s of idle samples; one wait caps at 5000 ms on the web
  revyl device wait --duration-ms 5000 --session-id "$SID" --json --intent "$INTENT" > /dev/null 2>&1
done
echo "$SID" > "$OUT/session-id"
```

Then, after the trap has stopped the session:

```bash
revyl run perf "$SID" --id-kind session --json --intent "$INTENT" > "$OUT/perf-final.json"
```

- Don't use `set -e`: a failed step exits non-zero and prints `Error: …` on stderr; it's evidence to judge, not a reason to skip the stop.
- Drop a relaunch whose `launch-N.json` `status` isn't `launched`.
- `start.json` has `session_id` and `viewer_url`; the viewer needs a sign-in to the same Revyl organization.
