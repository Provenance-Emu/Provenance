# Running one cell

Run this once per cell, one cell at a time, under an outer limit: `timeout -s TERM 15m bash cell.sh` (on macOS, `gtimeout` from coreutils). Keep it under `.verify/matrix/<run-id>/`, not in the repository.

```bash
set -u
RUN=matrix-20261204-2101   # one run id for the whole matrix
CELL=02-dark               # this cell's name from plan.json
OUT=".verify/matrix/$RUN/$CELL"; mkdir -p "$OUT"
INTENT="revstack /matrix $RUN cell $CELL: replay the cart flow"
APP=<app-id>; BUILD=<build_id>

revyl device start --platform ios --app-id "$APP" --build-version-id "$BUILD" \
  --device-model "iPhone 16" --os-version "iOS 18.5" --appearance dark \
  --timeout 300 --no-open --json --intent "$INTENT" > "$OUT/start.json" 2> "$OUT/start.err"
SID=$(jq -r '.session_id // empty' "$OUT/start.json")
[ -n "$SID" ] || { echo "start failed" > "$OUT/inconclusive"; exit 0; }
trap 'revyl device stop --session-id "$SID" --wait --json --intent "$INTENT" > "$OUT/stop.json" 2>&1' EXIT
trap 'exit 143' TERM INT

revyl device a11y get --session-id "$SID" --json --intent "$INTENT" > "$OUT/settings.json" 2> "$OUT/settings.err"
n=0
step() {  # step <instruction|validation|navigate|wait|kill_app|open_app> "<text>"
  n=$((n+1)); local f; f=$(printf '%s/%02d-%s' "$OUT" "$n" "$1")
  case "$1" in
    instruction|validation) revyl device "$1" "$2" --session-id "$SID" --json --intent "$INTENT" > "$f.json" 2> "$f.err" ;;
    navigate) revyl device navigate --url "$2" --session-id "$SID" --json --intent "$INTENT" > "$f.json" 2> "$f.err" ;;
    wait)     for ((ms = ${2:-2} * 1000; ms > 0; ms -= 5000)); do   # one wait caps at 5000 ms on the web
                revyl device wait --duration-ms "$(( ms < 5000 ? ms : 5000 ))" --session-id "$SID" --json --intent "$INTENT" > "$f.json" 2> "$f.err"
              done ;;
    kill_app) revyl device kill-app --session-id "$SID" --json --intent "$INTENT" > "$f.json" 2> "$f.err" ;;
    open_app) revyl device launch --session-id "$SID" --json --intent "$INTENT" > "$f.json" 2> "$f.err" ;;
  esac
  revyl device screenshot --session-id "$SID" --out "$f.png" --json --intent "$INTENT" > /dev/null
}
step validation "The product catalog is visible."
step instruction "Search for the first product, open it, add one to the cart and open the cart. If there is no search field, do nothing."
step validation "The cart holds exactly one of that product with its price and quantity."
step validation "Every label, price and icon on screen is readable against its background."
# text-size, landscape and display-size cells end with the layout check instead;
# the baseline runs both.
```

- Don't use `set -e`: a failed step exits non-zero, and it is evidence to judge, not a reason to skip the rest of the cell or the stop.
- `start.json` has `session_id`, `viewer_url`, `device_model` and `os_version`. The viewer needs a sign-in to the same Revyl organization; share it as is, and never create public links unless the person asks.
- `--timeout` counts idle seconds between steps; `screenshot` doesn't reset it.

## Reading a step

Each `NN-<type>.json` holds the step's JSON; a failed step prints it again with `Error: …` on stderr, which is why stderr goes to `NN-<type>.err`.

| Field | Means |
| --- | --- |
| `success` | The step ran and, for a validation, held |
| `step_output.status` | `success`, or `failed` for an instruction that couldn't finish. A step that ended uncertain says so here or in `status_reason` (such as `typed_text_unverified` or `click_unconfirmed`) |
| `step_output.validation_result` | A validation's verdict: `true` held, `false` failed. Missing with a non-zero exit: inconclusive |
| `step_output.status_reason` | The reason to quote; for an instruction it names a crash when the agent saw one |
| `step_output.reasoning` | The reason to quote when `status_reason` is empty, which it usually is for a validation |
| `step_output.reflections[]` | Corrective attempts; after one, quote the last entry's `reasoning` |

## Saved-test cells

When the flow is a saved test that can't be replayed step by step, run the test per cell (device, OS version and orientation only):

```bash
revyl test run <test-id> --build-id <build_id> --device-model "iPhone 16" --os-version "iOS 18.5" \
  --orientation landscape --no-open -t 900 --json --intent "revstack /matrix $RUN cell $CELL: run the saved test"
```

It waits for the run and prints one JSON object: `success`, `status`, `task_id`, `report_url`, `build_version` and, on failure, `error_message`. `revyl test report <task_id> --json` has the step breakdown. `revyl test run` has no appearance, text-size or accessibility flags, so list those cells under Not covered.
