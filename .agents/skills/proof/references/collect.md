# Collecting evidence with the revyl CLI

Everything comes from the `revyl` CLI. Media links it returns are signed and short-lived: fetch each to a file at once, and never write the link itself anywhere you keep.

```bash
RUN="proof-$(date +%m%d)-$(openssl rand -hex 2)"; OUT=".verify/proof/$RUN"; mkdir -p "$OUT/raw" "$OUT/media"
SID=<session id>
```

## Device sessions (cloud browser, iOS simulator, Android emulator)

| Evidence | Command | What to read |
| --- | --- | --- |
| Report | `revyl device report --session-id "$SID" --json > "$OUT/raw/report.json"` | `session_status`, `platform`, `device_model`, `os_version`, `build_version`, `app_name`, `started_at`, `duration_seconds`, `report_url`, and `steps[]`: `step_type`, `step_description`, `status`, `status_reason`, `type_data.validation_result`, `type_data.validation_reasoning`, and `actions[].screenshot_reference` with `screenshot_reference_taken` |
| A check's screenshot | `revyl agent evidence "<screenshot_reference>" --json`, then fetch its `download_url` to `$OUT/media/E<n>.png` | `content_type`, `size_bytes`, and `device_session_id`, which must equal `$SID` |
| Video and timeline | `revyl session download "$SID" --include-full-video --no-clips --output-directory "$OUT/raw/session" --json` | `video.mp4`, and `timeline.json`: `actions[]` with `step_execution_order`, `action_label` and `video_timestamp_start` and `video_timestamp_end` in seconds into the video. Take times from here: a validation step's own `video_timestamp_start` in the report can be empty. `action_label` holds navigated URLs, so redact it. The video is published after the session ends; the command waits up to 30 minutes for it and fails fast when there is none |
| Device or console logs | `revyl run logs "$SID" --id-kind session --json > "$OUT/raw/logs.json"` | `lines[].Raw`, each with its time. On the web these are console messages and failed or refused requests with their full URLs, so redact them |
| Network capture | `revyl device report --session-id "$SID" --artifact network --download --output "$OUT/raw/network.json"` | Only where the platform captured traffic; "not available" goes under Not covered |
| Requests seen live | The `revyl device requests --json` output the run saved | `device requests` reads a live session only, so a finished session has only what the run kept |

Fetch a screenshot right after resolving it:

```bash
revyl agent evidence "$REF" --json --intent "proof: resolve a check's screenshot" > "$OUT/raw/E1.json"
curl -fsS --max-time 60 -o "$OUT/media/E1.png" "$(jq -r .download_url "$OUT/raw/E1.json")"
jq 'del(.download_url)' "$OUT/raw/E1.json" > "$OUT/raw/E1.meta.json" && rm "$OUT/raw/E1.json"
```

Validation steps carry one action whose `screenshot_reference` (taken `before_action`) is the screen the validator judged: that is the screenshot for a check. Other actions' references are taken after the action, often mid-load, so use them only when the run's claim is about that moment. When an action has no reference, take a frame from the video at its `timeline.json` time instead, and caption it as a video frame:

```bash
ffmpeg -loglevel error -i "$OUT/raw/session/video.mp4" -ss <video_timestamp_start from timeline.json> -frames:v 1 "$OUT/media/E2.png"
```

## The clip

Pick the decisive moment: the failing check, the finding, or the main action a passing check depends on. Cut 5 to 20 seconds around it from the `timeline.json` times, scaled down so the page stays small:

```bash
ffmpeg -loglevel error -i "$OUT/raw/session/video.mp4" -ss <start - 2> -to <end + 2> \
  -vf "fps=10,scale=960:-2" -c:v libx264 -crf 30 -preset veryfast -an -movflags +faststart "$OUT/media/clip.mp4"
```

Session videos have a variable frame rate and few keyframes, and a still page may hold one frame for seconds. Put `-ss` after `-i` so the cut lands on the exact second instead of the nearest keyframe, and keep `fps=10` so the clip has frames to play. Then look at its first, middle and last frames: they must show what the caption says. Keep it under about 4 MB, and mask it before you inline it ([redaction.md](redaction.md)).

In a web session with several tabs, the video follows the active tab.

## Test executions

A test or workflow run's task id works with `revyl session download <task-id>`, and `revyl run summary <task-id> --json` gives the outcome and the step list. `revyl run inspect <task-id> --section actions --json` lists actions with their `screenshot_reference`; resolve those with `revyl agent evidence` as above. `revyl run logs`, `revyl run network` and `revyl run perf` read the run's captured logs, traffic (iOS) and CPU and memory.

## Cloud Macs

`revyl computer report <computer_session_id> --json` and `revyl computer get <computer_session_id> --full --json` give the steps and their results. Cloud Mac sessions have no session video in the CLI, and `revyl session download` doesn't accept them, so the screenshots are the ones the run saved with `revyl computer screenshot` (tie each to its check by time), and the clip goes under Not covered.

## Each skill's runs

| Run | Where its evidence is | Sessions to collect |
| --- | --- | --- |
| /verify | Its verdict block, and the screenshots and validation JSON under `.verify/` | Its one session |
| /chaos | `.verify/chaos/<run-id>/`: probes, findings table, reruns | Every session, including each finding's rerun; `N of M` comes from the original run plus its reruns |
| /repro | `.verify/repro/<run-id>/`: attempts and variations | Every attempt; `N of M` is how many attempts reproduced |
| /matrix | `.verify/matrix/<run-id>/<cell>/` | One session per cell; the page shows one row per cell |
| /perf | `.verify/perf/<run-id>/` | The baseline's and the candidate's; the numbers come from its comparison table and the reports it saved |
| /explore | `.verify/explore/<run-id>/` | The exploration's sessions and any crash confirmation |

When a run's notes say something its saved files don't back, that claim goes under Not covered.
