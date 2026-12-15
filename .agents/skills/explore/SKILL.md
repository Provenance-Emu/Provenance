---
name: explore
description: Use on "/explore", "explore my app", "map the app", "what screens and flows does this build have", "find dead ends and crashes" or "is anything unreachable". It runs one bounded Revyl exploration of an iOS, Android or web build through the revyl CLI (revyl explore run, bounded by explorers and minutes) and reads the result from revyl atlas. It returns the screens and flows found, crashes, dead ends, screens the app has but this run couldn't reach, and suspicious states, each with a screenshot, and ends with one verdict, pass, fail or inconclusive, the exploration and session links, and what wasn't covered.
metadata:
  internal: true
---

# /explore

Let Revyl's explorers loose on one build for a bounded time and come back with a map: the screens they reached, the flows they walked, and every place the app crashed, trapped the user, or showed something wrong. You start one exploration, watch its clock, read the map it built from Revyl's Atlas, check each problem against its screenshot and the explorer's own steps, confirm a crash once, and end with one verdict.

/explore runs on the `revyl` CLI, one command per step. Pass `--json` and `--intent "<what this step is for>"` on every call, and `--session-id <id>` on every device call after `start`, `stop` included: without it a command acts on whichever session the directory last started. Read results from the JSON fields named here. On a non-zero exit, `device` commands may print the reason only on stderr, so keep stderr in its own file and read both.

## What invoking /explore authorizes, and what it never does

- **One exploration, bounded.** Invoking /explore is the go-ahead for one exploration with **one explorer** (one device session) for at most **10 minutes** (`--max-duration 10m`), and one short device session to confirm a crash. More explorers or more time need the person's word: each explorer is a billed session, and the CLI's defaults (3 explorers, 30 minutes) are too big for an unasked run.
- **It stops on time.** The run starts with `--no-wait`, so you hold its `run_id` from the first second; you poll it, and cancel it with `revyl explore cancel <run-id>` if it outlives its bound by 5 minutes or the script dies. Without `--no-wait`, the CLI prints the `run_id` only at the end, and its own `--timeout` only stops waiting while the exploration keeps running.
- **The explorer acts like a user.** It taps, types and navigates, so tell it what's off limits in `--instructions`: never place an order, pay, send a message or email, invite anyone, or delete data. Explore builds pointed at a preview, dev or staging backend, never one that writes to production.
- **Signed-in areas need a way in.** Pass sign-in guidance with `--auth-instructions` and credentials only as stored launch variables (`--launch-var <key>`); never put a password in instructions, `--intent` or the report. Without them, the signed-in part of the app goes under Not covered.
- **Publishes its result page inside the person's organization,** a Revyl artifact only its members can open, and nothing else: it never posts the page anywhere or makes a session public. Skipped when the person asks for Markdown only, or when /proof runs /explore.
- **Never fabricate a finding or a pass.** A crash, dead end or suspicious state is reported only with its evidence: the explorer's step and its reason, and a screenshot you have read.
- **Signed links and hosts stay out.** Atlas JSON carries signed screenshot URLs and session reports carry signed media URLs: strip every `*_url` field except `report_url` and `viewer_url` before you save JSON ([references/reading-results.md](references/reading-results.md#strip-signed-links)). For a private web origin, filter its hostname out of everything you keep.

## 1. Pick the app, the build and the bounds

1. **App:** `revyl atlas apps --json` (`apps[].id`, `name`, `platform`, `atlas_ready`) or `revyl app list --json`.
2. **Build:** the person's build id, or `revyl build which --app <app-id> --json` (`build_id`, `build_version`, `branch_name`). Pin it with `--build-id` so the map is one build's map.
3. **Confirm the build runs the change.** Pick from facts, never from a branch name. When the person asks about a change, the build must contain its commit: read the build's `versions[].metadata.commit_sha` from `revyl build list --app <app-id> --json`, deepen a shallow clone (`git fetch --unshallow`), and run `git merge-base --is-ancestor <change commit> <commit_sha>`. Components deploy separately, so when the change lives in a backend or service, read that component's release sha and check it the same way. Not an ancestor, or no commit sha or release sha you can find: INCONCLUSIVE, and don't start the exploration. With no change named, record the build id and its `commit_sha` as what ran.
4. **Bounds:** `--explorers 1 --max-duration 10m --idle-timeout 3m` by default. `--strategy balanced` maps broadly; `surface-sweep` goes for breadth, `journey-focus` for one flow the person names, `hard-edges` hunts for errors. The CLI has no step limit; the minutes are the bound.
5. **What the app already knows:** if `atlas_ready` is true, save `revyl atlas graph --app <app-id> --build <build_id> --json`, stripped, as `atlas-before.json` **before** you start: afterwards it includes this run. It tells "unreachable this run" from "never seen".

## 2. Dry-run, then smoke-test what's new

- **Dry-run for free first.** Check the app and build ids resolve (`revyl build list`), and every flag against `revyl explore run --help`; the CLI refuses an out-of-range `--explorers` or duration locally, before anything starts. There is no free dry run of an exploration itself, so get the instructions right before you launch.
- **Smoke-test new command shapes.** Before a crash confirmation that uses a command shape you haven't run before, spend one 2-minute session (`--timeout 120`, under `timeout -s TERM 2m`) on it and stop it. The commands in this skill need none.

## 3. Run one exploration

Start, poll and cancel with the script in [references/run-script.md](references/run-script.md), under `timeout -s TERM 20m`. The exploration is done when `execution_status` is `completed`, `failed` or `cancelled` and `atlas_status` has settled (`completed`, `partial`, `failed`, or `not_started` after a failure); Atlas processing takes a minute or two after the explorers finish. `revyl explore status` exits non-zero when a finished exploration didn't succeed, so read `outcome` and `success` from its JSON rather than the exit code. Check `explorers_launched`: a free first exploration or a short concurrency budget can change it.

## 4. Read what it found

For each `explorer_sessions[].device_session_id`, read the explorer's own steps (`revyl run summary <id> --id-kind session --json`), its report (`revyl device report --session-id <id> --json --no-actions`), and this run's map (`revyl atlas graph --app <app-id> --report-id <report_id> --flows --screenshot-dir … --json`). The commands, their fields and the strip filter are in [references/reading-results.md](references/reading-results.md).

## 5. Classify, and read every screenshot

Sort the evidence into screens, flows, crashes, dead ends, unreachable screens and suspicious states with the rules in [references/classify.md](references/classify.md), and open every screenshot you cite. Rule out the harness first: an explorer can misread a screen, fail a step for its own reasons, or stop when it hits the time bound. A finding needs the screenshot to agree.

**Confirm a crash once** in one short session on the same build, stopped in an `EXIT` trap ([references/classify.md](references/classify.md#confirm-a-crash)), and say "reproduced 2 of 2" or "1 of 2". Read the confirmation's validation from its fields: `step_output.validation_result` is the verdict; quote `step_output.status_reason`, or when it's empty `step_output.reasoning`, or after a corrective action the `reasoning` of the last entry in `step_output.reflections`. A non-zero exit with no `validation_result` is inconclusive. A step that ended `uncertain` (such as `typed_text_unverified` or `click_unconfirmed`) may have worked: check it with a screenshot and a `validation`, never count it as passed or failed.

- **FAIL:** a crash, or a dead end on a primary flow (one a user needs to finish a task), reproduced or seen twice in the run.
- **PASS:** the exploration completed, mapped more than the entry screen, and found nothing above a suspicious state that a user can recover from.
- **INCONCLUSIVE:** the build doesn't contain the change, the exploration failed or was cancelled before mapping more than a screen or two, the explorer spent the run stuck at sign-in or setup, or Atlas processing failed.

## 6. Confirm the end and report

1. `revyl explore status <run-id> --json` shows a final `execution_status`, every `explorer_sessions[].session_status` has ended, and the crash-confirmation session's `stop.json` says `stopped: true` (if not, stop it once more, then `revyl device report --session-id <id> --no-steps --json` must show `session_status` `completed` or `failed`).
2. Report with the verdict block and the findings table in [references/report.md](references/report.md), and attach the screenshot of every finding. Artifacts stay under `.verify/explore/<run-id>/`; scripts stay out of commits unless the person asks.
3. Hand back the result page by [references/revyl-artifact.md](references/revyl-artifact.md), with the explorer's `device_session_id` as its session: the findings table or one line `No findings.`, each finding's screenshot, and the screens and flows inside `<details>`. On the kit page, finding ids and the counts from the Atlas graph carry `inline-reason`.
