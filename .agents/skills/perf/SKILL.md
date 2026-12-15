---
name: perf
description: Use on "/perf", "did this build get slower", "measure launch time / FPS / memory for <flow>", "compare performance with main" or "check this build for perf regressions". It measures one iOS or Android flow on a Revyl cloud device through the revyl CLI (relaunch time, CPU, memory and FPS from revyl device perf and revyl run perf, network calls from revyl device requests) and, given a baseline build (the newest build on main, or a build id), measures that too on the same device and compares. It ends with one verdict, pass, fail or inconclusive, a table of numbers with deltas against thresholds the person can set, the session links, and what wasn't measured.
metadata:
  internal: true
---

# /perf

Find out whether a build is slower, heavier or chattier than the one before it. You run the same flow on the same device model, once on the candidate build and once on the baseline, sample relaunch time, CPU, memory, FPS and network calls, and compare the two against regression thresholds. With no baseline you still get the numbers, judged against the person's budgets if they gave any.

/perf runs on the `revyl` CLI, one command per step. Pass `--json` and `--intent "<what this step is for>"` on every call, and `--session-id <id>` on every call after `start`, `stop` included: without it a command acts on whichever session the directory last started. Read results from the JSON fields named here. On a non-zero exit, `device` commands may print the reason only on stderr, so keep stderr in its own file and read both.

/perf measures iOS simulators and Android emulators. `revyl device perf` reports nothing for a cloud browser or a cloud Mac, so neither is a /perf target: say so under Not covered.

## What invoking /perf authorizes, and what it never does

- **Two sessions, one at a time:** one for the candidate and one for the baseline, plus one rerun of the candidate only to confirm a regression. Sessions are billed to the key's organization.
- **Every session is bounded and stopped.** Each starts with `--timeout 300` (idle seconds), runs under an outer time limit, and is stopped in an `EXIT` trap by its own `--session-id`, passed or failed. The background samplers (`device perf`, `device requests`) are killed before the stop. Never stop a session you didn't start.
- **User-level only.** /perf measures what one user's run of the flow costs on one device. It never load-tests a backend, floods an endpoint or replays traffic.
- **Never on production data.** Measure builds pointed at a preview, dev or staging backend; records the flow writes carry the run's prefix (`perf-<run-id>-`) and are deleted before the report.
- **Publishes its result page inside the person's organization,** a Revyl artifact only its members can open, and nothing else: it never posts the page anywhere or makes a session public. Skipped when the person asks for Markdown only, or when /proof runs /perf.
- **Never fabricate a number or a pass.** A metric the platform doesn't report is "not measured", never zero. If the flow fails on either build, its numbers aren't comparable.
- **Secrets** never go into step text, `--intent`, artifacts or the report. Network rows are kept redacted: method, status, host and path, no query strings, headers or bodies.

## 1. Pin the builds, the change, the device and the flow

1. **Candidate:** the build the person names, or `revyl build which --app <app> --json` (`build_id`, `build_version`, `branch_name`).
2. **Baseline,** only if the person gave one: "main" or another branch is `revyl build list --app <app> --branch main --limit 1 --json` (`versions[0].id`, `versions[0].version`); "the previous build" is the next version after the candidate in `revyl build list --app <app> --branch <branch_name> --limit 2 --json`; a build id is used as is. Both builds must be the same app and platform.
3. **Confirm the candidate runs the change.** Pick from facts, never from a branch name. Read each build's `versions[].metadata.commit_sha` from `revyl build list --app <app> --json` and write both down. When the person asks about a change, deepen a shallow clone (`git fetch --unshallow`) and run `git merge-base --is-ancestor <change commit> <candidate commit_sha>`. Components deploy separately, so when the flow's numbers depend on a backend or service change, read that component's release sha and check it the same way. Not an ancestor, or no commit sha or release sha you can find: INCONCLUSIVE, and don't start a session.
4. **Device:** one exact `Model` and `Runtime` pair from `revyl device targets --platform <ios|android> --json`, the same for both builds.
5. **The flow:** 2 to 6 steps, from a saved test (`revyl test inspect <test-id> --json`: `tasks[].step_type`, `tasks[].step_description`; replay `instruction`, `validation`, `navigate` and `wait` steps) or from the person's words. It ends in at least one validation, so you know both builds did the flow.
6. **Thresholds:** the person's, or the defaults in [references/metrics.md](references/metrics.md). A metric regresses only when it crosses **both** its relative and its absolute floor.

## 2. Dry-run, then smoke-test what's new

- **Dry-run for free first.** Check the device pair against `revyl device targets --json`, both build ids against `revyl build list`, and every flag against `--help`. Don't dry-run with `revyl device start`: a value the CLI accepts locally can still provision a billed session before the worker refuses it.
- **Smoke-test new command shapes.** Before the first measurement, spend one 2-minute session (`--timeout 120`, under `timeout -s TERM 2m`) on every command shape you haven't run before, such as a step type the flow needs, and stop it. A flow that uses only the commands in this skill needs none.

## 3. Measure each build

Run the script in [references/measure-script.md](references/measure-script.md) once per build, candidate first, each under `timeout -s TERM 15m`. It times 5 relaunches with a `kill-app` round-trip control, streams `revyl device perf` and `revyl device requests` while the flow runs, and stops the session in its `EXIT` trap.

- **Relaunch time** is wall-clock: `revyl device launch --json` returns only `bundle_id` and `status` (`launched`). Compare **median launch minus median kill-app**, never raw launch times, because each session can land on a different device host with a different round trip. It is process start, not time to first frame; say so in the report.
- **The numbers you compare** come from Revyl's finalized capture once the session has stopped: `revyl run perf <session-id> --id-kind session --json`. `partial: true` means it hasn't finalized: wait a minute and read it again. The fields are in [references/metrics.md](references/metrics.md#reading-the-numbers).
- **Read each step from its JSON.** A validation's verdict is `step_output.validation_result`; quote `step_output.status_reason`, or when it's empty `step_output.reasoning`, or after a corrective action the `reasoning` of the last entry in `step_output.reflections`. A non-zero exit with no `validation_result` is inconclusive. If a validation is `false`, the build didn't do the flow: don't compare its numbers.
- **A step that ended `uncertain`** (such as `typed_text_unverified` or `click_unconfirmed`) may have worked: take a screenshot and check with a `validation` before you redo it; never count it as passed or failed.
- **Stop is confirmed, not assumed.** `stop.json` must say `stopped: true`. `stopped: false` with `stop_requested: true` means cleanup was still running: stop once more, then `revyl device report --session-id <id> --no-steps --json` must show `session_status` `completed` or `failed`.

## 4. Compare and judge

Build one table: each metric for the candidate and the baseline, the delta (absolute and %), the threshold, and ✓ or ✗.

| Row | When |
| --- | --- |
| ✓ | Measured on both builds and within its threshold |
| ✗ regression | Past both floors of its threshold, and reproduced on one rerun of the candidate ("2 of 2") |
| uncertain | Past its threshold once but not on the rerun ("1 of 2"), or within 1.5× of its threshold on one sample each: listed, never failing |
| not measured | The platform or the capture didn't report it (no samples, `capture_running: false`, nothing captured on the network) |
| info | Single-session extremes (CPU `P95` and `Max`, `min_fps`), reported but not gated unless the person set a threshold |

Network: list new hosts and paths, ones that disappeared, and any request that now fails.

- **FAIL:** a regression past its threshold reproduced, or the flow fails on the candidate while it passes on the baseline.
- **PASS:** both builds did the flow, every gated metric stayed within its threshold, and relaunch time plus at least one of CPU and memory were measured. With no baseline, PASS needs the person's budgets, and every measured metric within them.
- **INCONCLUSIVE:** the candidate doesn't contain the change, a session didn't start, the flow failed on the baseline, the key metrics weren't measured, or there was neither a baseline nor a budget (report the numbers anyway).

## 5. Confirm the end and report

1. Every session the run started shows `session_status` `completed` or `failed` in `revyl device report --session-id <id> --no-steps --json`; stop any that doesn't by `--session-id`. Delete any `perf-<run-id>-` records the flow created.
2. Report with the verdict block and table in [references/report.md](references/report.md). Artifacts stay under `.verify/perf/<run-id>/`; scripts stay out of commits unless the person asks.
3. Hand back the result page by [references/revyl-artifact.md](references/revyl-artifact.md), with the comparison table as written in the report and one session line per build (candidate, then baseline). The metrics are measured on this machine, not stored in Revyl, so say so under the table; on the kit page their rows carry `inline-reason="measured on this machine with revyl device perf"`, the title and first line state the verdict in words with no numbers, and each build's session is a pair of queries (`run`, `run2`).
