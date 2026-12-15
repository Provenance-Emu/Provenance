# A run script

Adapt this to the bug. It keeps cleanup in an `EXIT` trap that tolerates its own errors, so the session stops and the run's records go even when a step fails. Don't use `set -e`: a failed command is evidence to judge, not a reason to skip cleanup. Keep the script under `.verify/repro/<run-id>/`, not in the repository, and run it with `timeout -s TERM 20m bash .verify/repro/<run-id>/run.sh`.

```bash
set -u
RUN="repro-$(date +%m%d)-$(openssl rand -hex 2)"; OUT=".verify/repro/$RUN"; mkdir -p "$OUT"
SID=""; WEB_APP_ID=""
finish() {
  if [ -n "$SID" ]; then
    revyl device stop --session-id "$SID" --wait --json --intent "repro: stop the run's session on exit" > "$OUT/stop.json" 2>&1
    jq -e '.stopped == true' "$OUT/stop.json" > /dev/null 2>&1 ||
      revyl device stop --session-id "$SID" --wait --json --intent "repro: stop again" > "$OUT/stop-2.json" 2>&1
    revyl device report --session-id "$SID" --no-steps --json --intent "repro: confirm the session ended" > "$OUT/report.json" 2>&1
  fi
  # delete every record named "$RUN-*" through the product's API or CLI here
  [ -n "$WEB_APP_ID" ] && revyl app delete "$WEB_APP_ID" --force --json --intent "repro: delete the run's web app" > "$OUT/app-delete.json" 2>&1
  true
}
trap finish EXIT
trap 'exit 143' TERM INT

WEB_APP_ID="$(revyl app create --name "$RUN-web" --platform web --json --intent "repro: a web app for this run only" | jq -r .id)"
revyl device start --platform web --app "$WEB_APP_ID" --url https://demo.playwright.dev/todomvc/ \
  --open=false --timeout 600 --json --intent "repro: start" > "$OUT/start.json"
SID="$(jq -r .session_id "$OUT/start.json")"
d() { revyl device "$@" --session-id "$SID" --json --intent "repro: $1"; }

d screenshot --out "$OUT/01-start.png" > /dev/null
d type --target "the What needs to be done? input" --text "$RUN item" > /dev/null
d key ENTER > /dev/null
date -u +%FT%TZ > "$OUT/trigger_at"
for t in 1 5 10; do
  d screenshot --out "$OUT/burst-$t.png" > /dev/null
  d wait --duration-ms 3000 > /dev/null
done
d validation "The list shows exactly one todo named $RUN item" > "$OUT/check-1.json"
jq '{result: .step_output.validation_result, reason: (.step_output.status_reason // .step_output.reasoning)}' "$OUT/check-1.json"
d requests --no-follow > "$OUT/requests-1.json"
d logs --no-follow > "$OUT/logs-1.jsonl"
```

The trap runs `stop` with `--session-id` even after a failed step, checks `stopped: true` and stops once more if it isn't, then reads the report to confirm the session ended. The session's `--timeout` (idle seconds) is the backstop if even that fails.
