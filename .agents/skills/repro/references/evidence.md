# Capturing the evidence

Arm everything just before the step that should fail, and keep it under `.verify/repro/<run-id>/`. Every command passes `--session-id "$SID" --json --intent "…"`.

## The recording

| Platform | How |
| --- | --- |
| iOS, Android | `revyl device record start` just before the trigger, and `revyl device record stop --output "$OUT/repro.mp4"` once the bug has shown or the window is over. A recording stops itself after 3 minutes or about 160 MiB, so record the span, not the whole run. Stopping the session discards a recording that wasn't stopped |
| Web | `record` isn't available on web. After the session stops, `revyl session download "$SID" --include-full-video --no-clips --output-directory "$OUT/session" --json` saves `video.mp4` and `timeline.json`. Each action in `timeline.json` has `video_timestamp_start`; cut the span around the trigger with `ffmpeg -ss <start-5> -to <start+45> -i "$OUT/session/video.mp4" -c copy "$OUT/repro.mp4"` |
| Cloud Mac | No span recording: `revyl computer screenshot <computer_session_id> --out "$OUT/<nn>.png" --json` at each moment of the burst, and list the missing clip under Not covered |

## Logs and requests

Snapshot both right after the observation window, before the next attempt:

```bash
revyl device requests --session-id "$SID" --no-follow --json --intent "repro: requests after attempt 1" > "$OUT/requests-1.json"
revyl device logs --session-id "$SID" --no-follow --json --intent "repro: logs after attempt 1" > "$OUT/logs-1.jsonl"
jq -r '.items[]' "$OUT/logs-1.jsonl" | awk -v t="<trigger time, UTC ISO>" '$1 >= t'
```

- `logs --no-follow --json` pages through everything the session captured and prints one JSON object per page, so read it with `jq -r '.items[]'` across all of them. Each line starts with its UTC timestamp: logcat on Android, OSLog on iOS, and the page's console and failed requests on web.
- `requests --no-follow` keeps only the most recent entries (`dropped_before_cursor` says older ones fell off), so take it right after the window.
- On web, requests carry an origin, a status and an anonymized route pattern (`/:segment/:segment`), so they show that a request happened and how it ended, not which endpoint it was. On iOS and Android they carry method, status, timing and URL. The `url_origin` field holds the target host: filter it out before you keep the file.

## Watching over time

Right after the trigger, take a burst of screenshots and keep the session alive, since `screenshot` doesn't reset the idle timeout:

```bash
T0=$(date +%s)   # right after the trigger
for t in 1 5 10 20 30 45; do
  while [ $(( $(date +%s) - T0 )) -lt "$t" ]; do sleep 0.5; done
  revyl device screenshot --session-id "$SID" --out "$OUT/burst-$t.png" --json --intent "repro: +${t}s after the trigger" > /dev/null
  revyl device wait --session-id "$SID" --duration-ms 500 --json --intent "repro: keep the session alive" > /dev/null
done
```

Each `screenshot` takes about a second, so write down the real offsets. On web, `wait --duration-ms` caps at 5000.

If the bad state clears inside the window, find out why before you believe it. On web, the app's start-up console lines appearing again mean the page reloaded; a sign-in page means the sign-in expired; a token refresh or sign-out line can also explain it. The harness clearing a bug is not the product fixing it.
