# The /explore report

```markdown
**Verdict: PASS | FAIL | INCONCLUSIVE**: <one sentence>
- App: <app>, build <build_version> (<build_id>, commit <commit_sha>), <platform> on <device>
- Session: exploration <report_url>; explorer <session report_url>
- Checked: <n screens, n flows, n steps (n failed)>; crashes ✗/✓, dead ends ✗/✓
- Not covered: <signed-in areas, screens not reached, time bound hit, and why>

| # | Kind | Where | What happened | Evidence |
| --- | --- | --- | --- | --- |
| F1 | Crash | Account tab | The app stops when the Account tab is tapped (reproduced 2 of 2) | step 3 "keeps stopping"; `confirm-crash/01-after.png`; video 1:05–1:49 |

Screens (n): <name (area)>, …
Flows (n): <path_label>, …
Unreachable: <screen: why>, …
Sessions: <n started, n ended, none left running>
```

Artifacts under `.verify/explore/<run-id>/`: `run.json`, `status.json`, `atlas-before.json`, per explorer `summary.json`, `report.json` and `graph.json` stripped of signed URLs, `screens/`, and `confirm-crash/`.
