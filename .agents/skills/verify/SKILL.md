---
name: verify
description: Use on "/verify", "verify my change", "check that this works end to end" or "prove the PR works". It verifies the current change in this repository on Revyl, or a URL or app the user names. You read the diff to see what changed (an iOS or Android app, a website, a signed-in flow, or an app or tool that runs on a Mac), pick the platform, drive one Revyl session step by step with the revyl CLI, and end with one verdict, pass, fail or inconclusive, with the session link and what was checked.
metadata:
  internal: true
---

# /verify

Prove the current change works the way a user would see it, on a Revyl cloud browser, iOS simulator, Android emulator or cloud Mac, and end with one verdict. You drive the session yourself with the `revyl` CLI, one command per step; `revyl device --help` and `revyl computer --help` list every command.

Invoking /verify is the go-ahead for the sessions this check needs, one at a time. Sessions are billed, so don't open more than you need, and always stop what you start. It also publishes the result page inside your Revyl organization (§5), and nothing else.

## 1. Work out what changed

**Only a URL or an app, no change.** When the user names a URL or an app to check and there is no change behind it (no diff, or a diff unrelated to what they asked), skip items 1 to 3 of this list: there's no diff to read, platform to map from it or merge to confirm. Sections 2 to 6 still apply. Pick the platform from the target: an `https://` URL is a cloud browser, or a cloud Mac with Safari if they ask for Safari; a Revyl app runs on its own platform (`revyl app list --json` shows it; for one name on both, pick iOS unless they say Android); a macOS app or tool is a cloud Mac. Then write the checks as item 4 of this list says, from what the user asked, and when they asked only to verify the target, check that it opens and its main screen shows what it's for. When the target is production, or you can't tell, it's view-only: the checks only navigate, read, search and filter, and never create, run, start, stop, delete, invite, pay or save. In the report, name the target in place of the change.

1. Read the change: `git status`, `git diff`, and on a branch `git diff $(git merge-base HEAD origin/main)`, or the pull request the user named. Read its description for a repro.
2. Pick the platform from what the diff touches:

| The change is in | Verify on |
| --- | --- |
| An iOS or Android app (Swift, Kotlin, React Native, Flutter, Expo …) | An iOS simulator or Android emulator. Pick iOS when the app builds for both, unless the change is Android-only |
| A website or web app | A cloud browser |
| A page or screen behind sign-in | The same platform, started signed in with a session profile |
| A macOS app, a command-line tool or build that runs only on macOS, or a page that must be checked in Safari | A cloud Mac |
| A cross-platform command-line tool | This machine: build it here at the commit under test and run it against a local fake of the service it calls, so nothing is billed. Use a cloud Mac only for macOS-only behavior |

3. If the change is merged, confirm the environment runs it: read its release sha, deepen a shallow clone, and run `git merge-base --is-ancestor <merge sha> <release sha>`. Components deploy separately (frontend, backend, workers), so check the one the change lives in. A refusal such as `screen_ax_unsupported` means the host doesn't have it yet: that's INCONCLUSIVE, not FAIL. Not an ancestor, or no release sha you can find: INCONCLUSIVE; don't start a session.
4. Write 1 to 4 checks before you start. Each one names where to start, what to do and the visible result that counts as a pass, and becomes one `revyl device validation`. Check what the change is meant to do for a user, not what the code says.

## 2. Set up

- Install the CLI if `revyl version` fails: `curl -fsSL https://revyl.com/install.sh | sh`, or `brew install RevylAI/tap/revyl`, or `uv tool install revyl`.
- `revyl auth status` checks the sign-in and starts nothing. If it fails, ask the user to run `revyl auth login` or set `REVYL_API_KEY`. Never print or commit the key.
- Pass `--json` and `--intent "<what this step is for>"` on every `revyl` call: JSON is what you read back, and the intent is recorded with the command so a failure can be traced to what you meant. On a non-zero exit, `device` and `app` commands may print the reason only on stderr; `computer` commands print `{error, error_code}` JSON. Read both.

## 3. Put the change where Revyl can reach it

Revyl runs in the cloud. A browser session can't open `localhost` (`--url` refuses it) or a private network.

- **Web:** the change must be deployed at a public `https://` URL, such as a preview deployment. If there is none, ask the user for one; without it the verdict is inconclusive. The cloud browser gives the first page 20 seconds: a development server that builds a page on its first request can miss that, and `revyl device start` then fails with `Couldn't open <host>: the site didn't respond within 20 seconds`. Right before you start, request each page the check visits (`curl -sS -o /dev/null -w "%{time_total}\n" --max-time 120 <url>`) at most 3 times, until it answers in well under 20 seconds; if it still doesn't, the result is INCONCLUSIVE with that reason.
- **iOS, Android:** upload a build of the change with `revyl build upload` and start the session on its build version id, or use the app's newest build on the branch. A dev server on this machine can reach the simulator or emulator with `revyl device tunnel <port>`.
- **Cloud Mac:** cloud Macs come with paid Revyl plans. Get the code onto the Mac with `revyl computer exec`, such as cloning a public repository, then build and run it there. `revyl computer tunnel` routes a Mac's localhost ports to this machine.

## 4. Start one session and run the checks

```bash
mkdir -p .verify
APP_ID="$(revyl app create --name verify-todomvc --platform web --json --intent "verify: a web app for the demo" | jq -r .id)"
revyl device start --platform web --app "$APP_ID" --url https://demo.playwright.dev/todomvc/ --open=false --timeout 600 --json --intent "verify: open the change's preview" > .verify/start.json
SID="$(jq -r .session_id .verify/start.json)"
revyl device type --session-id "$SID" --target "the What needs to be done? input" --text "Buy milk" --json --intent "verify: add a todo"
revyl device key ENTER --session-id "$SID" --json --intent "verify: submit the todo"
revyl device validation "The list shows Buy milk and the footer says 1 item left" --session-id "$SID" --json --intent "verify: check 1" > .verify/check-1.json
revyl device screenshot --session-id "$SID" --out .verify/check-1.png --json --intent "verify: evidence for check 1"
revyl device stop --session-id "$SID" --wait --json --intent "verify: done, release the session"
```

A value the CLI accepts locally can still provision a session before the worker refuses it. When you dry-run, use only inputs the CLI is documented to refuse, and treat any other dry-run start as billed.

`start` prints the `session_id` and the session link (`viewer_url`); keep both. Pass `--session-id <id>` on every later command: without it, a command acts on whichever session this directory last started, which may not be yours.

A web session needs a Revyl web app (`--app <web app id>`). Create one once with `revyl app create --name <name> --platform web --json` and reuse its `id`, or put it in `build.profiles.<name>.web.app_id` in `.revyl/config.yaml` so `start` reads it from there. An app stays in the organization: delete one this run created with `revyl app delete <id> --force --json` (without `--force` it asks for confirmation, even with `--json`).

| Platform | Start it with |
| --- | --- |
| Web | `revyl device start --platform web --app <web app id> --url https://…` |
| iOS, Android | `revyl device start --platform ios --app-id <app id>` (newest build on the branch), or `--build-version-id <id>`; `--platform android` likewise |
| Signed in | Add `--session-profile <name>` from the project's `.revyl/config.yaml`, or `--cookies-file <storage state>` on web |
| Safari | Start a Mac with `revyl computer create --os macos --inference --wait --timeout 30m --json` (its id is `computer_session_id`), then `revyl device start --platform web --app <web app id> --browser safari --computer <computer_session_id> --url https://…` |
| Cloud Mac | `revyl computer create --os macos --inference --wait --timeout 30m --json` (its id is `computer_session_id`; `validation` and `extract` run on the computer's own model, and without `--inference` they're refused with `step_engine_unavailable`; `instruction` falls back to hosted); drive it with `revyl computer exec`, `click`, `type`, `key`, `validation`; end it with `revyl computer stop <computer_session_id>` |

- Reach the changed screen with exact actions (`tap --target`, `type --target … --text`, `key`, `scroll`, `navigate --url`) or `revyl device instruction "<one step>"` when you can only describe it, then run one `validation` per check, right after the steps it needs.
- Read each step's result before the check that depends on it. A step that exits non-zero (such as `target_not_found`: a search box that already holds text no longer matches "the Search input") did nothing, so the check after it would judge the wrong screen: fix the step instead of running the check.
- On a cloud Mac, Command is `cmd` (`revyl computer key <id> --key cmd+,`; `--mods` on `click` and `scroll` takes `shift`, `ctrl`, `alt` and `cmd`). `type` types into whatever has focus, so `click --target` the field first; to replace its text, press `key --key cmd+a` before you type. `move` puts the pointer on a point without clicking, for a tooltip or a hover-only control.
- On Android, `navigate` to a web URL opens Chrome's first-run screens. Tap past them (Use without an account, then No thanks) before the check.
- Write each step as one sentence about what is visible. Never put passwords, keys or customer data in step text: it is sent to Revyl and printed. Type a secret with `type --text-env <VARIABLE NAME>`.
- Screenshots go to `.verify/`, which you can gitignore. CLI output can print the page's host, so keep a private preview host out of anything you publish.
- **Always stop the session**, including after a failure: `revyl device stop --session-id <session_id> --wait`, or `revyl computer stop <computer_session_id>`. `--timeout` (idle seconds) is the backstop if you can't. A stop warning that cleanup isn't confirmed is common: `revyl device report --session-id <id> --json` showing `session_status` `completed` or `failed` settles it.

## 5. Report one verdict

Only a check decides the verdict, never a step that merely ran.

Read each check's JSON. `revyl device validation` prints `{success, step_output: {validation_result, status, status_reason, reasoning}}` and exits non-zero unless the check passed:

- **Pass:** `step_output.validation_result` is `true` for every check you ran, and at least one ran. A session that only acts or takes screenshots is never a pass. For a command-line change, an exact assertion on the command's output, exit code or captured request counts as a check.
- **Fail:** a check about the change has `validation_result` `false`. Quote `status_reason`; when it's empty, quote `reasoning`, or after a corrective action the `reasoning` of the last entry in `step_output.reflections`.
- **Inconclusive:** a check exited non-zero with no `validation_result` (such as `step_failed` or `validation_result_missing`), or anything else stopped the run before its checks answered: the environment doesn't run the change yet (such as `screen_ax_unsupported`), an instruction Revyl couldn't carry out, a session that didn't start, a sign-in or config error, a plan refusal, or no URL or build to open. Never report it as a pass or a fail.

On a cloud Mac, `revyl computer validation` prints `status` instead: `passed` is a pass, `failed` a fail (quote `status_reason`), and `uncertain` is inconclusive. Its reasons can be a bare score, so pair a passing check with one false control statement, and read the screenshot yourself.

Report it like this:

```markdown
**Verdict: PASS | FAIL | INCONCLUSIVE**: <one sentence>
- Change: <branch or pull request>, <commit>
- Session: <the session link (`viewer_url`); on a cloud Mac, the `computer_session_id`, plus the `viewer_url` of any Safari session that ran inside it>
- Checked: <each check, ✓ or ✗, with Revyl's reason for a ✗>
- Not covered: <anything you couldn't check, and why>
```

Then hand back the result page by [references/revyl-artifact.md](references/revyl-artifact.md), with the run's files under `.verify/verify/<run-id>/`. Its frame fits /verify as written: one table row per check, from each validation's JSON, and the decisive screenshot of each check inside `<details>`. On the command-line route no session ran: the rows are this machine's assertions, the page has no session or snapshot line, and the kit page doesn't apply.

## 6. On a fail or inconclusive, read the session's report

`revyl device report --session-id <id> --json` prints the session's status and each step with its verdict and reasoning, after the session ended. It opens no session, so it's also a safe way to confirm a session ended.

| What stopped it | Next |
| --- | --- |
| A failed validation | Read the reasoning and look at the screenshot. If it shows the app doing the right thing for the steps that ran, the check is wrong: fix the check. Otherwise the change is: say so. |
| A step that ended uncertain (such as `typed_text_unverified` or `click_unconfirmed`) | It may have worked: take a screenshot and check with a validation before redoing it; never count it as passed or failed |
| An instruction or tap Revyl couldn't carry out | Make the step more specific or split it, or tap by coordinates read off the last screenshot. If what it needs may be missing, check for that with a validation. |
| A web start that says the site didn't respond within 20 seconds | Setup, not a verdict on the change: request the page at most 3 times as §3 says, then start once more; if it still fails, INCONCLUSIVE with that reason |
| The session didn't start or ended under you | Start it once more. If it fails again, the run is inconclusive; `revyl device doctor` names the cause. |
| Not signed in | Ask the user to run `revyl auth login` or set `REVYL_API_KEY`. |
| A plan or upgrade refusal | Tell the user; don't retry. |

Change one thing and run the failed check once more, at most. Every step runs Revyl's agent again and is billed, so don't rerun to probe.

## More

`revyl device <command> --help` documents every command and flag. For a check that must run unattended in CI, run the same `revyl` commands in a CI step, or save it as a Revyl test and run it with `revyl test run` or `revyl workflow run`.
