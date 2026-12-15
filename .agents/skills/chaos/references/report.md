# Severity and the report

## Severity

| Severity | Means | Examples |
| --- | --- | --- |
| S1 critical | Data loss, a security or privacy leak, money moved twice, a user locked out | Another account's data shows; markup runs as script; a double charge |
| S2 high | Duplicate or corrupted records, a silent failure, paid work that isn't released, a state only a reload or support can fix | Two records from one double click; a device still held after the app was killed; "saved" but the server has nothing |
| S3 medium | The user loses work or is misled, but can recover | Input lost after a rotation; a stale screen that hides a newer change |
| S4 low | Cosmetic or confusing, with no harm | A stale label until reload; an unbounded name breaking a notification |

## The report

```markdown
**Verdict: PASS | FAIL | INCONCLUSIVE**: <one sentence>
- Flow: <the flow>, <commit, deploy sha or build>
- Change: <base>..<head> or the pull request, and why this flow was picked (when the diff picked it)
- Session: <the session link>
- Checked: <each probe, ✓ or ✗, with the reason for a ✗>
- Not covered: <each probe you didn't run, and why>

| # | Severity | Probe | What happened | Repro | Evidence | Changed area |
| --- | --- | --- | --- | --- | --- | --- |
| F1 | S2 | Double click | Two workflows were created from one double click | Open Create, fill a name, double-click Create | `04-double-click.png`; 2 rows named chaos-…-dbl | `CreateWorkflowDialog.tsx`: submit handler |

Cleanup: <records, runs and sessions created, and their end state>
```

Fill "Changed area" with the changed file or area a finding most likely comes from, or `-` when it predates the change or the flow was named rather than picked from a diff.

Attach the decisive screenshots. Artifacts stay under `.verify/chaos/<run-id>/`, which is gitignored.
