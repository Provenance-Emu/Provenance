# The /matrix report

```markdown
**Verdict: PASS | FAIL | INCONCLUSIVE**: <one sentence>
- Flow: <the flow or test>, <app>, build <build_version> (<build_id>, commit <commit_sha>)
- Session: <one viewer link per cell, in the grid below>
- Checked: <cells that passed ✓, cells that failed ✗ with the failed check>
- Not covered: <axes or cells not run or not applicable, and why>

| Cell | Device | OS | Appearance | Text | Orientation | Other | Verdict | Failed check | Screenshot | Session |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 01 baseline | iPhone 16 | iOS 18.5 | light | default | portrait | none | ✓ pass | | `01-baseline/04-validation.png` | <viewer_url> |
| 03 text ax-xl | iPhone 16 | iOS 18.5 | light | ax-xl | portrait | none | ✗ fail | "The quantity buttons are cut off" (2 of 2) | `03-text-ax-xl/04-validation.png` | <viewer_url> |
| 04 landscape | iPhone 16 | iOS 18.5 | light | default | landscape | none | n/a: the app stays portrait | | `04-landscape/04-validation.png` | <viewer_url> |

Failed cells: <list, or none>
Flow findings (seen on the baseline too): <list, or none>
Sessions: <n started, n ended (completed or failed), none left running>
```

A contact sheet (the baseline and each failed cell's screenshot at the same step, side by side) makes the grid readable at a glance; build one with any image tool you have and save it as `grid.png`.

Artifacts under `.verify/matrix/<run-id>/`: `plan.json`, and one folder per cell with `start.json`, `settings.json`, each step's JSON, stderr and screenshot, and `stop.json`.
