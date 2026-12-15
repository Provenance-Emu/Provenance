# The run script

A run script keeps all this honest. Expect the harness to fail before the product does, so make it crash-proof: cleanup lives in an `EXIT` trap that tolerates its own errors, runs on `TERM` and `INT` too, and never depends on the probes finishing. Don't use `set -e`; a failed command is evidence to judge, not a reason to skip cleanup. Keep it in `.verify/chaos/<run-id>/`, not in the repository:

```bash
set -u
RUN="chaos-$(date +%s)"; OUT=".verify/chaos/$RUN"; mkdir -p "$OUT"
SID=""; WEB_APP_ID=""
finish() {
  [ -n "$SID" ] && revyl device stop --session-id "$SID" --wait --json --intent "chaos: stop the run's session on exit" > "$OUT/stop.json" 2>&1
  # cancel every run id this script recorded, then delete every record named "$RUN-*" through the app's API
  [ -n "$WEB_APP_ID" ] && revyl app delete "$WEB_APP_ID" --force --json --intent "chaos: delete the run's web app" > "$OUT/app-delete.json" 2>&1
  true
}
trap finish EXIT
trap 'exit 143' TERM INT

WEB_APP_ID="$(revyl app create --name "$RUN-web" --platform web --json --intent "chaos: a web app for this run only" | jq -r .id)"

revyl device start --platform web --app "$WEB_APP_ID" --url https://demo.playwright.dev/todomvc/ --open=false --timeout 300 --json --intent "chaos: start" > "$OUT/start.json"
SID="$(jq -r .session_id "$OUT/start.json")"
d() { revyl device "$@" --session-id "$SID" --json --intent "chaos: $1"; }

d type --target "the What needs to be done? input" --text "$RUN baseline" > /dev/null
d key ENTER > /dev/null
d validation "The list shows one todo named $RUN baseline" > "$OUT/baseline.json"

d type --target "the What needs to be done? input" --text "$RUN double" > /dev/null
d key ENTER > /dev/null
d key ENTER > /dev/null
d validation "The list shows exactly one todo named $RUN double" > "$OUT/double-enter.json"
d screenshot --out "$OUT/02-double-enter.png" > /dev/null

d type --target "the What needs to be done? input" --text "$RUN reload" > /dev/null
d key ENTER > /dev/null
d navigate --url https://demo.playwright.dev/todomvc/ > /dev/null
d validation "The list still shows a todo named $RUN reload" > "$OUT/reload.json"
d screenshot --out "$OUT/03-after-reload.png" > /dev/null
```

Check `stopped: true` in `stop`'s output, and repeat the stop once if it isn't. Run it with `timeout -s TERM 20m bash .verify/chaos/run.sh`, so the run has a hard stop and the `EXIT` trap still stops the session. The session's `--timeout` (idle seconds) is the backstop if even that fails.
