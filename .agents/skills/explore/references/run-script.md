# Running one exploration

Run under an outer limit, `timeout -s TERM 20m bash explore.sh`, and keep the script under `.verify/explore/<run-id>/`, not in the repository.

```bash
set -u
RUN=explore-20261204-2100; OUT=".verify/explore/$RUN"; mkdir -p "$OUT"
INTENT="revstack /explore $RUN: one bounded exploration"
APP=<app-id>; BUILD=<build_id>; RUN_ID=""
finish() {
  if [ -n "$RUN_ID" ] && ! jq -e '.execution_status | IN("completed","failed","cancelled")' "$OUT/status.json" > /dev/null 2>&1; then
    revyl explore cancel "$RUN_ID" --json --intent "$INTENT: cancel on exit" > "$OUT/cancel.json" 2>&1
  fi
  true
}
trap finish EXIT
trap 'exit 143' TERM INT

revyl explore run "$APP" --build-id "$BUILD" --explorers 1 --max-duration 10m --idle-timeout 3m \
  --strategy balanced --no-wait --json --intent "$INTENT" \
  --instructions "Map every screen you can reach. Never place an order, pay, send a message or email, invite anyone, or delete data; stop at those steps and note them." \
  > "$OUT/run.json" 2> "$OUT/run.err"
RUN_ID=$(jq -r '.run_id // empty' "$OUT/run.json")
[ -n "$RUN_ID" ] || { echo "launch failed" > "$OUT/inconclusive"; exit 0; }

deadline=$(( $(date +%s) + 15*60 ))   # max-duration plus 5 minutes
while :; do
  revyl explore status "$RUN_ID" --json --intent "$INTENT: poll" > "$OUT/status.json" 2> "$OUT/status.err"
  jq -e '.execution_status as $e | .atlas_status as $a |
    ($e == "cancelled") or (($e == "completed" or $e == "failed") and ($a == "completed" or $a == "partial" or $a == "failed" or $a == "not_started"))' \
    "$OUT/status.json" > /dev/null && break
  [ "$(date +%s)" -lt "$deadline" ] || { revyl explore cancel "$RUN_ID" --json --intent "$INTENT: over its bound" > "$OUT/cancel.json" 2>&1; break; }
  sleep 30
done
```

`run.json` and `status.json` have `run_id`, `build_id`, `branch_name`, `execution_status`, `atlas_status`, `outcome`, `success`, `report_url`, `explorers_requested`, `explorers_launched`, `findings_count` and `explorer_sessions[]` (`device_session_id`, `session_status`, `report_url`). The CLI warns on stderr when it trims the explorer count.
