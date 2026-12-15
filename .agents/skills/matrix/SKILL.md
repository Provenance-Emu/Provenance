---
name: matrix
description: Use on "/matrix", "run <flow> across devices", "check <flow> in dark mode / large text / landscape", "does it work on iOS 18 and an iPad" or "test this screen across OS versions and accessibility settings". It runs one iOS or Android flow across a bounded matrix of Revyl cloud devices (models and OS versions from revyl device targets, light and dark, text size, landscape, contrast and other accessibility settings) through the revyl CLI, one session at a time, at most 8 cells. It ends with one verdict, pass, fail or inconclusive, a grid of per-cell verdicts with a screenshot each, the session links, and the cells that failed.
metadata:
  internal: true
---

# /matrix

Run one flow across the devices and settings your users actually have, and find the cells where it breaks: a button that leaves the screen at the largest text size, a label that vanishes in dark mode, a layout that falls apart in landscape, a crash on one OS version. Every cell is a fresh Revyl cloud device started with that cell's settings before the app opens, the same flow replayed on it, and one verdict per cell.

/matrix runs on the `revyl` CLI, one command per step. Pass `--json` and `--intent "<what this step is for>"` on every call, and `--session-id <id>` on every call after `start`, `stop` included: without it a command acts on whichever session the directory last started, which may be another agent's. Read results from the JSON fields named here. On a non-zero exit, `device` commands may print the reason only on stderr, so keep stderr in its own file and read both.

Cells run on iOS simulators and Android emulators. Text size, appearance and the accessibility settings don't exist on a cloud browser or a cloud Mac, so neither is a matrix target: say so under Not covered and point the person at /verify.

## What invoking /matrix authorizes, and what it never does

- **At most 8 cells, one session at a time.** Invoking /matrix is the go-ahead for up to 8 device sessions, run one after another, plus one rerun of a failed cell. Running cells side by side needs the person's word and a number (at most 4 at once); sessions are billed to the key's organization and count against its device slots.
- **Every session is bounded and stopped.** Each cell starts with `--timeout 300` (idle seconds), runs under an outer time limit, and is stopped in an `EXIT` trap by its own `--session-id`, passed or failed. Never stop a session you didn't start: another agent may share the API key.
- **Publishes its result page inside the person's organization,** a Revyl artifact only its members can open, and nothing else: it never posts the page anywhere or makes a session public. Skipped when the person asks for Markdown only, or when /proof runs /matrix.
- **One build for every cell.** Resolve the build once and pass its id to every cell, so a difference between cells is the setting, never a new upload.
- **Never on production data.** Run the flow against a build pointed at a preview, dev or staging backend. If the flow writes, every record carries the run's prefix (`matrix-<run-id>-`) and the run deletes what it created before it reports. Never run steps that pay, send messages or email to real people, or invite anyone.
- **Never fabricate a pass.** A cell that didn't run, or whose evidence is ambiguous, is inconclusive. Read every screenshot before you judge a cell.
- **Secrets** never go into step text, `--intent`, artifacts or the report: step text is sent to Revyl and stored in the session report. Credentials go in the app's stored launch variables (`--launch-var <key>`).

## 1. Pin the flow, the build and the change

1. **The flow.** Take it from a saved Revyl test or from the person's words:
   - Saved test: `revyl test inspect <test-id> --json` returns `tasks[]` (`step_type`, `step_description`), `app_id` and `platform`. /matrix replays `instruction`, `validation`, `navigate`, `wait`, `kill_app` and `open_app` steps. A test with module, script, code execution, extract or variable steps can't be replayed step by step; run it per cell with `revyl test run` ([references/cell-script.md](references/cell-script.md#saved-test-cells)), which covers device, OS version and orientation only, and list the other axes under Not covered.
   - Person's words: write 2 to 6 steps, each an `instruction` (what a user does) or a `validation` (what must be true on screen), ending with at least one validation: a cell is judged only on validations.
2. **The build.** `revyl build which --app <app> --json` gives `build_id`, `build_version` and `branch_name`; another build comes from the person or `revyl build list --app <app> --json` (`versions[].id`, `version`, `uploaded_at`). Use that one `build_id` for every cell.
3. **Confirm the build runs the change.** Pick from facts, never from a branch name. When the person asks about a change, the build must contain its commit: read the build's `versions[].metadata.commit_sha` from `revyl build list --app <app> --json`, deepen a shallow clone (`git fetch --unshallow`), and run `git merge-base --is-ancestor <change commit> <commit_sha>`. Components deploy separately, so when the flow depends on a backend or service change, read that component's release sha and check it the same way. Not an ancestor, or no commit sha or release sha you can find: INCONCLUSIVE, and don't start a session. With no change named, record the build id and its `commit_sha` as what ran.
4. **The environment.** A build of an unmerged change, or one pointed at a dev or staging backend, is fine; a build that talks to production only for a read-only flow.

## 2. Plan the matrix

Pick the axes the person asked for, or the defaults in [references/axes.md](references/axes.md) (device and OS pairs, appearance, text size, orientation, accessibility, locale), and keep the plan at 8 cells or fewer:

- **Cell 1 is the baseline:** the newest device and OS the person cares about, light, default text, portrait, no accessibility settings. Every other cell changes **one** axis from it, so a failure names its cause. Combine axes in one cell only when the person asks or the 8-cell budget forces it, and say so.
- **The baseline runs every matrix check** any cell runs (layout and readability), so each cell's failure can be held against the baseline on the same check.
- Write the plan to `.verify/matrix/<run-id>/plan.json` (cell name, flags, why) and show it to the person, one line per cell, before you start. `.verify/` is gitignored; add it to `.gitignore` if it isn't.

## 3. Dry-run the plan, then smoke-test what's new

- **Dry-run for free first.** Check every `Model` and `Runtime` pair against `revyl device targets --json`, every flag against `revyl device start --help`, that no cell asks a platform for a setting it refuses, and that the build id is in `revyl build list`. Don't dry-run with `revyl device start` itself: a value the CLI accepts locally can still provision a billed session before the worker refuses it, so treat any start as billed.
- **Smoke-test new command shapes.** Before the first cell, spend one 2-minute session (`--timeout 120`, under `timeout -s TERM 2m`) on every command shape the plan uses that you haven't run before, such as a step type or a setting flag new to you, and stop it. A plan that uses only the commands in this skill needs none: the baseline cell runs first and fails fast.

## 4. Run each cell

One cell is one session. The settings go on `revyl device start`, so the app opens already in that state, the way a user with those settings meets it. Run cells one at a time with the script in [references/cell-script.md](references/cell-script.md), each under `timeout -s TERM 15m`.

- **Confirm the cell is what it claims.** `revyl device a11y get --session-id <id> --json` reads back `font_size`, `appearance`, `increase_contrast`, `bold_text`, `reduce_motion` and `display_size` (`null` where the platform has no such setting). It has no orientation: check the screenshots are wider than tall, and `revyl device report --session-id <id> --no-steps --json` lists `launch_start_settings` (`kind`, `value`) next to `screen_width` and `screen_height`. A setting the cell asked for that isn't on screen makes the cell inconclusive, not a pass.
- **An app may not follow a setting.** A portrait-locked app stays portrait in a landscape cell, and an app with no dark theme stays light in a dark cell. Report that cell as not applicable, unless the person expects the app to support the setting.
- **The last validation is the matrix check:** the layout check for text-size, landscape and display-size cells, the readability check for dark and contrast cells.
- **Read each step from its JSON** ([references/cell-script.md](references/cell-script.md#reading-a-step)). A validation's verdict is `step_output.validation_result`; quote `step_output.status_reason`, or when it's empty `step_output.reasoning`, or after a corrective action the `reasoning` of the last entry in `step_output.reflections`. A non-zero exit with no `validation_result` is inconclusive.
- **A step that ended `uncertain`** (such as `typed_text_unverified` or `click_unconfirmed`) may have worked: take a screenshot and check with a `validation` before you redo it, and never count it as passed or failed.
- **Stop is confirmed, not assumed.** `stop.json` must say `stopped: true`. `stopped: false` with `stop_requested: true` means cleanup was still running: stop once more, then `revyl device report --session-id <id> --no-steps --json` must show `session_status` `completed` or `failed`.

## 5. Judge every cell

| Cell | When | Quote |
| --- | --- | --- |
| **pass** | Every validation returned `validation_result: true`, the settings read back as planned, and the screenshots agree | |
| **fail** | A validation returned `false`, or an instruction couldn't finish because of what this cell's screen shows (a button pushed off screen, text hiding a control, a crash to the home screen) | The check's reason and the screenshot |
| **uncertain** | A step ended `uncertain` and no validation settled it yet | Settle it with a screenshot and a `validation`; if you can't, the cell is inconclusive |
| **inconclusive** | The session didn't start, a setting didn't apply, a step errored for a reason outside the app, the host refused a setting it doesn't support yet (such as `screen_ax_unsupported`), or the session ended under you | The error |
| **not applicable** | The app ignores the cell's setting (stays portrait, has no dark theme) | The screenshot |

Before you call a cell fail, compare its screenshot with the baseline's at the same step, not only the two results: a model-judged check can pass the baseline and fail a cell on the same pixels. If the baseline shows the same problem, it's a finding about the flow, reported once, not against the cell. Rerun a failed cell once, alone, and say "reproduced 2 of 2" or "1 of 2". Don't rerun anything else.

If the **baseline** fails, stop: the remaining cells can't tell you anything about their settings.

- **FAIL:** the baseline failed, or a cell failed and reproduced.
- **PASS:** the baseline and every cell that ran passed (not-applicable cells aside), and at least half the planned cells ran.
- **INCONCLUSIVE:** the build doesn't contain the change, the baseline couldn't run, or more than half the cells were inconclusive.

## 6. Confirm the end and report

1. Every session the run started shows `session_status` `completed` or `failed` in `revyl device report --session-id <id> --no-steps --json`; stop any that doesn't by `--session-id`. Delete any `matrix-<run-id>-` records the flow created.
2. Report with the verdict block and the grid in [references/report.md](references/report.md), and attach the decisive screenshot of every failed cell. Artifacts stay under `.verify/matrix/<run-id>/`; scripts stay out of commits unless the person asks.
3. Hand back the result page by [references/revyl-artifact.md](references/revyl-artifact.md), with the grid as its table: one row per cell (the cell, its setting, its verdict, its checks passed of total from that cell's `revyl device report --json`, and its session id). A failed cell's failed check and screenshot go in `<details>`. On the kit page, each cell gets its own pair of queries (`run1`, `steps1`, …), its count binds, and the cell names carry `inline-reason`.
