# The /perf report

```markdown
**Verdict: PASS | FAIL | INCONCLUSIVE**: <one sentence>
- Flow: <the flow>, <app>, candidate <build_version> (<id>, commit <commit_sha>) vs baseline <build_version> (<id>, commit <commit_sha>), on <Model> <Runtime>
- Session: candidate <viewer_url>, baseline <viewer_url>
- Checked: <each gated metric ✓, or ✗ with its delta>
- Not covered: <metrics not measured, and why>

| Metric | Baseline | Candidate | Δ | Threshold | |
| --- | --- | --- | --- | --- | --- |
| Relaunch, median of 5, net of round trip (process start) | 412 ms | 455 ms | +43 ms (+10%) | 20% and 300 ms | ✓ |
| Peak RSS | 182 MiB | 241 MiB | +59 MiB (+32%) | 15% and 25 MiB | ✗ 2 of 2 |
| CPU average | 2.1% | 3.4% | +1.3 points (+62%) | 25% and 5 points | ✓ |
| CPU p95 (not gated) | 7.0% | 12.6% | +5.6 points | none | info |
| Requests | 14 | 14 | 0 | 25% and 5 | ✓ |

Network: <request counts, new or removed hosts and paths, new failures, or "not measured: nothing captured">
Sessions: <n started, n ended (completed or failed), none left running>
```

Artifacts under `.verify/perf/<run-id>/`: one folder per build with `start.json`, `launch-N.ms`, `perf.jsonl`, `perf-final.json`, `requests.csv`, step JSON and screenshots, and `stop.json`, plus `compare.json` with the table's numbers.
