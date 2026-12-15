# Metrics and thresholds

A metric regresses only when the candidate is worse than the baseline by more than **both** the relative and the absolute floor, so noise on a small number doesn't fail a build. Use the person's thresholds when they give them.

| Metric | Source | Regression when the candidate is worse by more than |
| --- | --- | --- |
| Relaunch, median of 5, net of the round trip | wall time of `revyl device launch` minus that of `revyl device kill-app` | 20% and 300 ms |
| CPU, average over the session | `run perf` → `cpu.Avg` (live: `device perf` → `items[].cpu.app_percent`) | 25% and 5 points |
| Memory, peak app RSS | `run perf` → `memory.Max` in MiB (live: `items[].memory_app.rss_kb`) | 15% and 25 MiB |
| FPS, average | `run perf` → `summary.avg_fps` (live: `items[].fps`) | 10% and 5 fps lower |
| Requests made by the flow | `device requests` | 25% and 5 more |
| Failed requests (status ≥ 400 or a transport error) | `device requests` | any new failing host and path |
| Slowest request | `device requests` | 30% and 300 ms |

Single-session extremes (CPU `P95` and `Max`, `min_fps`) swing with one slow frame or a relaunch: report them next to the gated numbers, but don't fail a build on them unless the person sets a threshold for one. One sample of each build is a small sample; say so when a delta sits within 1.5× its threshold.

## Reading the numbers

- **`revyl run perf <session-id> --id-kind session --json`** (after the session stops) returns `cpu` and `memory`, each with `Min`, `P50`, `P95`, `Max`, `Avg` and `Samples` (memory in MiB); `summary` with `avg_cpu_percent`, `peak_cpu_percent`, `peak_memory_rss_kb`, `avg_memory_rss_kb`, `avg_fps`, `min_fps`, `sample_count` and `duration_s`; and `partial`. It covers the whole session: relaunches, flow and the idle wait. Both builds run the same script, so the two are comparable. Save it as `perf-final.json`.
- **`perf.jsonl`** (live, from `revyl device perf --json`) has one object per poll with `capture_running` and `items[]`: `timestamp` (seconds since capture began), `cpu.app_percent`, `memory_app.rss_kb`, `memory_system` on Android, and `fps` on samples that have one. Use it to see when a spike happened. Fewer than 10 samples, or `capture_running: false` throughout, means it measured nothing.
- **`requests.jsonl`** (live, from `revyl device requests --json`) has one object per poll that captured something, with `items[]`: `method`, `url`, `status_code`, `duration_ms`, `start_time_s`, `request_body_size`, `response_body_size` and `error`. On Android only a debuggable build launched with the session is captured. An empty file means network is "not measured", not zero. `url` keeps query strings: write redacted rows (method, status, host, path without the query, duration) to `requests.csv` and delete the raw file.
- **After the fact:** `revyl run summary <session-id> --id-kind session --json` says under `artifacts.network_requests_available` whether any traffic was captured, and `revyl run network <session-id> --id-kind session --json` reads it (iOS only).
