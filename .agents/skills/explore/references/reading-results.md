# Reading what an exploration found

For each `explorer_sessions[].device_session_id` (`SID`):

| Command | What it gives |
| --- | --- |
| `revyl run summary <SID> --id-kind session --json` | `total_steps`, `failed_steps`, `failed_step_index`, and `steps[]` with `index`, `step_type`, `description`, `status`, `status_reason`: the explorer's own account of what it tried and where it failed |
| `revyl device report --session-id <SID> --json --no-actions` | The session's report id (`steps[0].report_id`), `tldr.key_moments[]` (`description`, `importance` such as `error` or `retry`), `tldr.insights[]`, `device_model`, `os_version`, and per step `video_timestamp_start` and `video_timestamp_end`, which point into the session video at a failure |
| `revyl atlas graph --app <app-id> --report-id <report_id> --flows --screenshot-dir "$OUT/screens" --json` | This run's map: `nodes[]` (`id`, `name`, `screen_kind`, `product_area`, `landmarks.entry\|hub\|terminal\|transient`, `observations`, `local_screenshot_path`), `edges[]` (`source.name`, `target.name`, `action_label`, `observations`) and `flows[]` (`label`, `path_label`, `depth`, `support` = times walked) |
| `revyl atlas graph --app <app-id> --build <build_id> --json` | Everything the Atlas knows for the build, every source included. Save it before the run as `atlas-before.json` |

## Strip signed links

`atlas graph` writes signed `screenshot_url`s even with `--screenshot-dir`, and `device report --json` carries signed media URLs. Strip every `*_url` field except `report_url` and `viewer_url` as you save, with jq 1.6 or later:

```bash
strip() { jq 'walk(if type == "object" then with_entries(select((.key | endswith("_url") | not) or .key == "report_url" or .key == "viewer_url")) else . end)'; }
revyl atlas graph --app "$APP" --report-id "$REPORT_ID" --flows --screenshot-dir "$OUT/screens" --json --intent "$INTENT" | strip > "$OUT/graph.json"
revyl device report --session-id "$SID" --json --no-actions --intent "$INTENT" | strip > "$OUT/report.json"
revyl run summary "$SID" --id-kind session --json --intent "$INTENT" | strip > "$OUT/summary.json"
```
