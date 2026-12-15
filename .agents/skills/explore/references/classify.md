# Classifying what the explorer found

| Kind | How you find it | Evidence to cite |
| --- | --- | --- |
| **Screens** | `nodes[]` of this run's graph | name, area, screenshot |
| **Flows** | `flows[]` (`path_label`, `support`) | the path |
| **Crash** | A step whose `status_reason` says the app stopped, crashed or closed; a `key_moments` entry with `importance: error` that says so; or an unasked jump to the OS home screen or launcher node (`screen_kind: home` in the `System state` area) | the step's description and reason, the video window, the screenshot of where the app fell to |
| **Dead end** | A non-terminal screen in this run's graph with no outgoing edge, or a step that failed because no control led onward. `landmarks.terminal` marks an intended end, such as an order confirmation, not a dead end | the screen and the failed step |
| **Unreachable** | A screen in `atlas-before.json` that this run never reached, or a screen the explorer was asked to reach and couldn't | the screen and why: signed-in only, off limits in the instructions, a crash on the way, out of time |
| **Suspicious state** | A screenshot showing an error banner, empty data where data belongs, placeholder or debug text, a stuck spinner, or a `retry` key moment | the screenshot and what's wrong in it |
| **Uncertain** | A step that ended uncertain, or a finding whose screenshot doesn't clearly agree with the explorer's reason | what's missing; settle it with the crash confirmation or list it as inconclusive |

## Confirm a crash

One short session on the same build, stopped in an `EXIT` trap, under `timeout -s TERM 5m`:

```bash
set -u
OUT=".verify/explore/$RUN/confirm-crash"; mkdir -p "$OUT"
INTENT="revstack /explore $RUN: confirm the crash once"
revyl device start --platform android --app-id "$APP" --build-version-id "$BUILD" \
  --timeout 300 --no-open --json --intent "$INTENT" > "$OUT/start.json" 2> "$OUT/start.err"
SID=$(jq -r '.session_id // empty' "$OUT/start.json")
[ -n "$SID" ] || { echo "start failed" > "$OUT/inconclusive"; exit 0; }
trap 'revyl device stop --session-id "$SID" --wait --json --intent "$INTENT" > "$OUT/stop.json" 2>&1' EXIT
trap 'exit 143' TERM INT

revyl device instruction "Tap the Account tab in the bottom navigation bar. If there is no Account tab, do nothing." \
  --session-id "$SID" --json --intent "$INTENT" > "$OUT/01-instruction.json" 2> "$OUT/01-instruction.err"
revyl device screenshot --session-id "$SID" --out "$OUT/01-after.png" --json --intent "$INTENT" > /dev/null
revyl device validation "The app is still open and shows the account screen; no app-stopped dialog and not the home screen." \
  --session-id "$SID" --json --intent "$INTENT" > "$OUT/02-validation.json" 2> "$OUT/02-validation.err"
```

- Don't use `set -e`: a failed step exits non-zero and prints `Error: <reason>` on stderr.
- The instruction's `step_output.status` is `failed` when it couldn't finish, and its `status_reason` names a crash when the agent saw one ("crashed with 'app keeps stopping'"). The validation's verdict is `step_output.validation_result`; a false one also has `success: false`.
- The confirmation screenshot is usually the better evidence: it catches the system's crash dialog, while the Atlas keeps only the screen the app fell back to.
- On a web build, start with `--platform web --app <web app id> --url <the page>`; a `wait` there caps at 5000 ms per call.
