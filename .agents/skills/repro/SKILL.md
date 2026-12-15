---
name: repro
description: "Use on \"/repro\", \"reproduce this bug\", \"can you repro <issue>\", \"does this still happen\" or when someone hands over a bug report (an issue, a Slack message, steps, a failed Revyl run). It reproduces the bug on the right Revyl cloud browser, iOS simulator, Android emulator or cloud Mac with the revyl CLI, tries at most 3 variations, and ends with REPRODUCED, NOT REPRODUCED or INCONCLUSIVE, the exact minimal steps, a recording, and the logs and network requests around the failure."
metadata:
  internal: true
---

# /repro

Turn a bug report into a yes or no. You read the report, pin down what should happen and what the reporter saw instead, confirm the environment runs the code the report is about, start one Revyl session on the platform, device, build and account the report names, follow the steps exactly, and watch for the reported behaviour. If it doesn't show, you change one thing at a time, at most three times. You end with one verdict, the shortest steps that still show the bug, a recording, and the logs and requests from around the moment it broke.

/repro drives Revyl with the `revyl` CLI, one command per step. Pass `--json` and `--intent "<what this step is for>"` on every call, and `--session-id <id>` on every call after `start`, `stop` included. On a non-zero exit, `device` and `app` commands may print the reason only on stderr, and `computer` commands print `{error, error_code}` JSON, so read both. `revyl <command> --help` is the reference.

## What invoking /repro authorizes, and what it never does

- **One bug per run, one session at a time.** Invoking /repro is the go-ahead for one Revyl session at a time, for at most 20 minutes in all (45 if the person asks for more), plus one 2-minute smoke session when the plan uses a command shape you haven't run before. Sessions are billed. A second session at the same time (two users, two devices) needs the person's word first.
- **At most 3 variations.** Attempt 1 follows the report as written. Then at most three variations, each changing one thing. After that you stop and report; you never keep trying.
- **User-level only.** /repro does what one user could do. It never load-tests, floods, scans or injects faults into infrastructure, even when the report says "under load".
- **Production is view-only.** On production you may navigate, read, search and filter. You never create, edit, delete, run, start, invite, pay or save there. A bug that needs a write reproduces on a preview deployment, a dev or staging environment or a build; when none exists, the verdict is INCONCLUSIVE and you say what you need.
- **Writes only test data.** Every record a run creates carries the prefix `repro-<run-id>-`, and the run deletes what it created before it reports. Never press anything that emails, invites or messages a real person, spends money, or starts paid work outside this session.
- **Publishes its result page inside the person's organization,** a Revyl artifact only its members can open, and nothing else: it never posts the page anywhere or makes a session public. Skipped when the person asks for Markdown only, or when /proof runs /repro.
- **Never fabricate a verdict.** REPRODUCED needs evidence you looked at. A step that didn't run, or a screenshot that doesn't show what you expected, is inconclusive until you know why.
- **Secrets:** passwords, API keys, tokens, sign-in links and codes, viewer links and private preview hosts never go into step text, a `--target`, an artifact or the report. Step text and navigated URLs are stored in the session's report. Type a secret with `type --text-env <VARIABLE NAME>`, and filter the target's hostname out of everything you keep: CLI output can print it as a bare hostname.

## 1. Read the report into a claim

Pick the run id (`RUN=$(date +%m%d)-$(openssl rand -hex 2)`) and keep everything under `.verify/repro/$RUN/`, which the repository should gitignore. Before you start anything, write `claim.md` there:

1. **Expected:** what should happen, in one sentence.
2. **Actual:** what the reporter saw instead, in one sentence you can check on a screen or in the logs. "The breadcrumb still shows the old name after a rename" is checkable; "renaming is broken" is not. If you can't write it, ask the person one question before you spend a session.
3. **Where:** platform, device model and OS, browser, app and build (a build version, a commit, a URL), environment, account or role, and locale or appearance when they matter.
4. **Preconditions:** the data and state the steps need.
5. **Steps:** numbered, one user action each, copied from the report. Mark any step you had to guess.
6. **How often:** always, sometimes, once.

A failed Revyl run, a Revyl session or the code the steps touch can fill the gaps; [references/reading-reports.md](references/reading-reports.md) has the commands. Reading the code often tells you the trigger and how long the bad state should last.

## 2. Confirm the target runs the code, then pick it

- **Prove what runs before you start.** Components deploy separately (frontend, backend, workers), so find the release sha of the one the bug lives in (a release or version endpoint, the deploy's record, or a build's `metadata.commit_sha` in `revyl build list --app <app> --json`). Deepen a shallow clone and run `git merge-base --is-ancestor <commit> <release sha>` for the commit the report is about: the commit it names, or the fix when the question is "does this still happen". Not an ancestor, or no release sha you can find: INCONCLUSIVE; don't start a session. A refusal such as `screen_ax_unsupported` means the host doesn't have a feature yet: INCONCLUSIVE, not NOT REPRODUCED.
- **Build:** the build the report names (`revyl build list --app <app> --json`, then `--build-version-id`), otherwise what the branch would install (`revyl build which --app <app> --json`). Write down the exact build version or commit.
- **Device:** the model and OS the report names (`revyl device targets`), with `--device-model` and `--os-version`. Without one, use the default and say so.
- **Web:** a public `https://` URL; cloud browsers can't reach `localhost` or a private network. A web session needs a web app: create one with the run's prefix, `revyl app create --name repro-$RUN-web --platform web --json`, and delete it in cleanup with `revyl app delete <id> --force --json`.
- **macOS apps and Safari-only bugs:** a cloud Mac, `revyl computer create --os macos --inference --wait --json` (its id is `computer_session_id`). Without `--inference`, `validation` is refused with `step_engine_unavailable`.
- **Sign-in without typing a password into a step:** `--session-profile <name>` from `.revyl/config.yaml`, `--cookies-file <storage state>` on web, or a password through `type --text-env`. A single-use sign-in link is a credential: never pass it to `--url` or `navigate`. The sign-in must outlast the run: one that expires mid-run lands on a sign-in page that looks like the bug went away.
- **Preconditions:** create the data the steps need through the product's own API or CLI before the session starts, with the run's prefix, so every attempt starts from the same state.

With no reachable target, no build, or no way to sign in, stop: INCONCLUSIVE, and say exactly what you need.

## 3. Dry-run, smoke-test, then start one bounded session

- **Dry-run for free first.** Check every command and flag the plan uses against `revyl device <command> --help`, and the platform, device and OS against `revyl device targets --json`. Don't dry-run with `revyl device start`: a value it accepts locally can still provision a billed session before the worker refuses it, so treat any dry-run `start` as billed.
- **Smoke-test on the CLI.** Before the first real attempt, spend one 2-minute session (`--timeout 120`, under `timeout -s TERM 2m`) on any command the plan uses that you haven't run before (a `key` value, a long `wait`, `record` on this platform), touching only the run's own data, then stop it. It finds wrong targets and sign-in problems before they cost a full attempt.
- **Start the real one** under an outer limit with an `EXIT` trap, so it stops on every exit. [references/run-script.md](references/run-script.md) is a script you can adapt:

```bash
revyl device start --platform <ios|android|web> <the target flags> --open=false --timeout 600 \
  --json --intent "repro: start the run's session" > "$OUT/start.json"
SID="$(jq -r .session_id "$OUT/start.json")"   # the session link is .viewer_url
```

`--timeout` counts idle seconds between action or check steps, and `screenshot` doesn't reset it. While you watch the screen or wait on the server, send `revyl device wait --duration-ms 500 --session-id "$SID"` at least every `--timeout`/2 seconds. On web, `wait --duration-ms` caps at 5000, and a larger value fails with an opaque 422.

## 4. Attempt 1: the report, as written

For each step, take `revyl device screenshot --session-id "$SID" --out "$OUT/<nn>-<label>.png" --json` first (a `--target` resolves against the latest screen, and a stale one fails with `stale_target`), do the step with one command (`tap`, `type --clear-first`, `navigate`, `swipe`, `back`, `key`, `launch`, `kill-app`, or `instruction` for a step that needs several), and read the screenshot before the next step. Use the report's own words for targets; described taps miss icon-only buttons, so tap those by `--x --y` from the dry run.

Arm the evidence before the trigger and watch over time after it. [references/evidence.md](references/evidence.md) has the per-platform commands for the recording, logs and requests, and the screenshot burst:

- Record the span on iOS and Android (`device record start` / `stop`); on web, cut the clip from the session video afterwards.
- Take screenshots at about 1, 5, 10, 20, 30 and 45 seconds after the trigger. "Stays wrong until reload", "wrong for 30 seconds" and "flickers" are different bugs.
- If the bad state clears, find out why from the logs before you believe it: a page reload, a sign-out or a token refresh can clear a bug the user would still see.
- When the bug is about data, read the record's real state from the server. It separates "the UI is stale" from "the server is wrong".

Judge the attempt against the claim's Actual sentence:

| The attempt | Means |
| --- | --- |
| **shown** | A screenshot or log line you read yourself shows the Actual behaviour |
| **not shown** | Every step ran on the right target, and the Expected behaviour held for the whole window: a `revyl device validation` of the Expected sentence came back `validation_result` `true` at the moment that matters |
| **didn't run** | A step failed, the target was wrong, the sign-in expired, or the session ended. Fix the harness and retry once; that retry isn't a variation |
| **uncertain step** | A step that ended `uncertain` (such as `typed_text_unverified` or `click_unconfirmed`) may have worked: take a screenshot and check with a `validation` before redoing it; never count it as done or failed |

Read a check's named fields, never its exit code alone. `revyl device validation` prints `step_output.validation_result`: `false` means the Expected sentence is false on screen. Quote `step_output.status_reason`; when it's empty, `reasoning`, or after a corrective action the `reasoning` of the last entry in `step_output.reflections`. A non-zero exit with no `validation_result` is inconclusive. On a cloud Mac, `revyl computer validation <computer_session_id> "<sentence>" --json` gives `status` `passed`, `failed` or `uncertain` (inconclusive); its reason can be a bare score, so pair it with one false control statement and read the screenshot. A validation judges the screen when you call it, not at the trigger: compare its time with your burst.

## 5. Variations, at most 3

When attempt 1 doesn't show the bug, change one thing per attempt (timing, state, device, account or input), picking what the report or the code points to; [references/variations.md](references/variations.md) has the commands for each. When the bug shows:

- **Confirm once** with the shortest steps you believe still trigger it. If it shows again, those are the minimal steps, "2 of 2"; if not, report the longer steps and "1 of 2".
- **A "sometimes" bug:** repeat the minimal steps up to 3 more times in the same session and report the rate, such as "3 of 5".

Stop when the bug has shown and been confirmed, or the variations are spent.

## 6. Stop, clean up and confirm the end

1. `revyl device stop --session-id "$SID" --wait --json`: check `stopped: true`, and repeat the stop once if it isn't. On a Mac, `revyl computer stop <computer_session_id> --json`.
2. `revyl device report --session-id "$SID" --json` must show `session_status` `completed` or `failed`; that also settles a stop warning that cleanup isn't confirmed. A session still running is reported, never left silently.
3. Delete every `repro-$RUN-` record and the run's web app, confirm each is gone, and write what you deleted to `$OUT/cleanup.json`.
4. Redact before anything leaves the machine: hosts in logs and requests, sign-in codes, tokens, viewer links. Black out a URL bar or a session list in a screenshot.

## 7. Report

```markdown
**Verdict: REPRODUCED | NOT REPRODUCED | INCONCLUSIVE**: <one sentence: what happens, and how often>
- Flow: <the claim's Actual sentence, from the report>, on <platform, device and OS or browser, build version or commit, environment, role>
- Session: <the session link (`viewer_url`); on a cloud Mac, the `computer_session_id`>
- Checked: <each attempt, ✓ shown or ✗ not shown, with what changed in it>
- Not covered: <what the budget or the CLI didn't reach, and why>

**Minimal steps** (reproduced N of M):
1. …

**Expected:** … **Actual:** … (<how long it lasts, and what clears it>)

**Evidence:** `repro.mp4` (<the span>), `<nn>-<label>.png`, and the log lines and requests from a few seconds before the trigger to the end of the window, redacted.

**Differs from the report:** <anything the run showed that the report got wrong or left out, or "nothing">

Cleanup: <records created and deleted, or what's left and why>
```

- **REPRODUCED:** an attempt showed the Actual behaviour and you read the evidence. Give the rate.
- **NOT REPRODUCED:** attempt 1 and every variation ran fully on a target proven to run the code, and the Expected behaviour held each time. Say what you'd need to go further (the reporter's build, account or device).
- **INCONCLUSIVE:** the environment doesn't run the code the report is about (not an ancestor, no release sha, or a refusal such as `screen_ax_unsupported`), no reachable target or build, no sign-in, a step Revyl couldn't do, a vague report, or an outcome the harness may explain.

Attach the clip and the decisive screenshots. Scripts stay out of commits unless the person asks.

Then hand back the result page by [references/revyl-artifact.md](references/revyl-artifact.md): the first line starts with REPRODUCED, NOT REPRODUCED or INCONCLUSIVE and the claim's Actual sentence; one line each for Expected and Actual; the attempts as a table (attempt, what changed, shown or not); the minimal steps, the session's steps and the decisive screenshots inside `<details>`. With several sessions, one session line each; on the kit page, one pair of queries each.
