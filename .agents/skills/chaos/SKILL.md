---
name: chaos
description: Use on "/chaos", "chaos-test my change", "chaos-test <flow>", "try to break <flow>", "hammer the sign-up flow" or "what happens if a user double-clicks / refreshes / closes the app here". With no flow named it reads the current change (the branch's diff or its pull request), picks the riskiest user flow the change touches, and aims the attacks at what changed. It attacks one user flow end to end the way an impatient, distracted user would, on a Revyl cloud browser, iOS simulator or Android emulator driven step by step with the revyl CLI, with double and slow re-clicks, reloads and back mid-operation, closing the tab or killing the app mid-operation, rotation, permissions and notifications mid-flow, bad input and stale links. It ends with one verdict, pass, fail or inconclusive, the session link, and a findings table with repro steps, evidence and severity.
metadata:
  internal: true
---

# /chaos

Find out how one flow holds up when a user does everything the happy path doesn't: clicks twice, reloads while it saves, closes the tab halfway, kills the app, rotates the phone, denies a permission, types nonsense, or comes back to a link that no longer exists. You drive the flow like a user with the `revyl` CLI, one command per step, attack it on purpose, check what must stay true after each attack, and end with one verdict and a list of what broke. Plain `/chaos` attacks the flow the current change touches; `/chaos <flow>` attacks the flow you name.

Pass `--json` and `--intent "<what this step is for>"` on every `revyl` call. On a non-zero exit, `device` and `app` commands may print the reason only on stderr, so read both. `revyl device --help` lists every command.

## What invoking /chaos authorizes, and what it never does

- **One flow per run, one session at a time.** A run picked from the diff may take a second flow when it's cheap (§1). Invoking /chaos is the go-ahead for the sessions this run needs, one at a time, for at most 20 minutes of attacks (45 if the person asks for more). Sessions are billed. A probe that needs two sessions at once needs the person's word first.
- **User-level only.** /chaos does what one person with a browser or a phone could do. It never load-tests, floods, scans, kills servers, or injects faults into infrastructure. "Rapid" means a user's rapid: at most 5 repeats of one action.
- **Never on production data.** Attack a preview deployment, a dev or staging environment, or a build. If the only place the flow runs is production, stop and say so; /verify can check production view-only.
- **Writes only test data the ask covers.** Every record a run creates carries the run's prefix (`chaos-<run-id>-`), and the run deletes what it created before it reports. Give records suffixes no other record contains (`-dbl`, `-del`, never `-base` beside `-base2`): searches and described taps match substrings.
- **Paid work has a budget.** Never press anything that sends email, invites or messages to real people, spends money, or starts paid work (a test run, a workflow run, a device, a build) unless that is the flow under test and the person said how many. Then that number is the budget: the first N starts are allowed, and the run stops at the next one.
- **Paid work never outlives the run.** Record every session id and every run id the moment you get it. When the run ends, for any reason, stop or cancel each one that isn't in a terminal state, and read it back to confirm.
- **Publishes its result page inside the person's organization,** a Revyl artifact only its members can open, and nothing else: it never posts the page anywhere or makes a session public. Skipped when the person asks for Markdown only, or when /proof runs /chaos.
- **Never fabricate a finding or a pass.** A probe that didn't run, or whose evidence is ambiguous, is inconclusive. Report what the evidence shows, with the caveat when the harness rather than the product may explain it.
- **Secrets:** passwords, API keys, sign-in links and private preview hosts never go into step text, arguments you'd publish, logs, artifacts or the report. Step text is sent to Revyl and printed. Type a secret with `type --text-env <VARIABLE NAME>`. CLI output, start errors included, can print the target host as a bare hostname, not only as a URL, so filter the hostname out of everything you keep. Revyl's Sessions list names a session after its web app, so mask that list in screenshots when the target is private.

## 1. Pick the flow, its invariants and its tripwire

**Which flow.** When the person names one (`/chaos <flow>`, "try to break sign-up"), that's the flow: go on to the list below. With no flow named (`/chaos`, "chaos-test my change"), the current change picks it:

1. Read the change: `git status`, `git diff`, and on a branch `git diff $(git merge-base HEAD origin/main)`, or the pull request the user named or the branch's open one. Read its description for what it's meant to do. Write down the diff as `<base>..<head>` (short shas) or the pull request number.
2. List the user flows the changed code sits on: for each changed file, follow its handlers, routes or endpoints back to the screen, form or action a user reaches it through.
3. If the diff touches no user flow (only docs, tests, CI, infrastructure or build config, or code no user action reaches), stop before any session: **Verdict: INCONCLUSIVE**: the change touches no user flow, with the diff and one line on what it changed instead of a session link.
4. Rank the flows by risk: writes records or state first, then money, credits, paid work or sign-in and permissions, then concurrency (shared records, background jobs, retries, optimistic updates), then new or reworked UI. Take the top one. Take the second as well only when it's cheap: the same platform and sign-in and a few more steps, in the same session.
5. Before anything billed, say in one line what you picked and why: `Target: <flow>, because <risk> in <files>, from <base>..<head>`.
6. Aim the attacks at what changed (§3). Pick the platform from the changed code as /verify does: an iOS or Android app runs on a simulator or emulator (iOS when it builds for both, unless the change is Android-only), a website on a cloud browser.

Before you start a session, write down:

1. **The flow:** where it starts, the user's steps, the visible end state, the records it writes and how to delete them.
2. **The invariants**, what must stay true after any attack. Most flows share these:
   - **Exactly once:** one user intent creates one record, sends one request that changes state, starts one run, charges once.
   - **Never silently lost:** if the app says it saved, the server has it; if it didn't, the user is told and keeps their input.
   - **Recoverable:** after an error, the user can retry without a reload; nothing stays stuck on a spinner or a disabled button.
   - **Consistent:** after a reload, the UI and the server agree.
   - **Released:** when the user leaves mid-operation (closes the tab, kills the app), whatever the server held for them (a device, a lock, a run) is released, and the app says so, within a stated time.
   - **Contained:** input renders as text, never runs; no other user's data appears; a missing or forbidden record says so instead of rendering empty. Check cross-account access only through the signed-in user's own requests: a CI or staff API key may carry admin rights that bypass the organization's scoping.
3. **The tripwire:** the actions the run must never take and the routes it must never call (running tests, starting devices, sending invites, paying), and the budget for any it may.

If the person named only a feature ("chaos-test workflows"), read the code to find the flow's entry point, its write requests and its client-side guards (disabled buttons, pending flags, debounce, confirm dialogs). Guards that rely on a pending flag are the first things to attack.

## 2. Pick the environment and start signed in

- Pick from facts, never from a branch name, and write down exactly what ran: a commit, a deploy's sha, or a build id.
  - **Unmerged change:** a preview deployment of the branch (a public `https://` URL), or a build uploaded with `revyl build upload`.
  - **Merged to dev or staging:** that environment, after confirming it holds the commit. Components deploy separately (frontend, backend, workers), so confirm the one the change or flow lives in runs the commit: read its release sha and run `git merge-base --is-ancestor <commit> <release sha>` in a deepened clone. A refusal such as `screen_ax_unsupported` means the host doesn't have it yet: INCONCLUSIVE, not a finding or a FAIL. Not an ancestor, or no release sha you can find: INCONCLUSIVE; don't start a session.
  - **Production:** not a /chaos target.
- A browser session can't open `localhost` (`--url` refuses it). On iOS and Android, `revyl device tunnel <port>` routes the app's connections to a server on this machine; on the web it doesn't, so use a public preview.
- **Web sessions need a web app** (`--app <web app id>`, or `build.profiles.<name>.web.app_id` in `.revyl/config.yaml`); `start` fails without one. For a private or preview origin, create one with the run's prefix, `revyl app create --name chaos-<run-id>-web --platform web --json`, start with `--app <its id> --url <the page>`, and delete it in cleanup (`revyl app delete <id> --force`), so the host and its URL builds don't outlive the run in the organization.
- **The sign-in must outlast the run.** A test sign-in that expires mid-run sends every later probe to the sign-in page, which looks like a string of findings. Check how long the sign-in lasts, and judge any probe that lands on a sign-in page as inconclusive, not as a finding.
- **Start signed in without typing a password into a step:** `--session-profile <name>` from the project's `.revyl/config.yaml`, `--cookies-file <storage state>` on web, or a single-use sign-in link the app offers, opened with `navigate`. Never put a reusable secret in a URL.
- **Warm the first page** (load it once yourself) before the session opens it, and if `start` fails, try once more before calling the run inconclusive.
- **Fresh by default.** Attacks on sign-in, sign-out, cookies, onboarding and first runs always use a fresh session.

```bash
revyl device start --platform web --app <app id> --url https://<preview>/ --open=false --timeout 300 --json --intent "chaos: start the run's session"
```

Keep the `session_id` and the session link (`viewer_url`) from its output. Pass `--session-id <id>` on every later call so nothing acts on another agent's session.

`--timeout` counts idle seconds between action or check steps; `screenshot` doesn't reset it. When a probe waits minutes on server state (a run, a build), send `revyl device wait --duration-ms 500` at least every `--timeout`/2 seconds, or start with a longer `--timeout`. On web, `wait --duration-ms` caps at 5000, and a larger value fails with an opaque 422: for longer waits, `sleep` in the script and send the 500 ms keep-alive.

## 3. Choose 5 to 8 attack themes

Pick the themes that fit the flow's risk, always starting with the baseline (run the happy path once; if it fails, stop: INCONCLUSIVE). A theme may carry several checks in the same session (create: double click, duplicate name, bad input). [references/probes.md](references/probes.md) lists every probe with its CLI command and the invariant it tests: double and slow re-clicks, reload, back, closing the tab or killing the app mid-operation, rotation and settings, permissions and pushes, bad input, cancel, interrupting a CLI command, and stale links. It also covers the `key` values the CLI accepts and how to open a second tab safely.

When the diff picked the flow, spend most themes on what it changed:

| The diff changed | Attack first |
| --- | --- |
| A save or submit handler, or the request behind it | Double submit, reload mid-save, a second tab editing the same record |
| A delete, a confirm dialog or an undo | Double-click the confirm, back after the delete, a stale link to the deleted record |
| Validation or an input field | Bad input: empty, very long, markup, emoji, pasted whitespace |
| Navigation, routing or a redirect | Back mid-operation, a stale or edited link |
| Something that starts work or polls (a job, a run, an upload) | Close the tab or kill the app mid-operation, cancel, a slow re-click |
| Sign-in, sign-out or permissions | A fresh session, a signed-in link opened while signed out, another account's record |
| Mobile lifecycle, layout or permissions | Kill and relaunch mid-operation, rotation or text size mid-form, revoking a permission or a push mid-flow |

## 4. Run the probes and read ground truth

**Dry-run the plan for free first.** Check every command and flag the plan uses against `revyl device <command> --help`, and the platform, device and OS against `revyl device targets --json`, before you open a billed session. Don't dry-run with `revyl device start`: a value it accepts locally can still provision a billed session before the worker refuses it.

**Then smoke-test on the CLI.** Before the first billed run, spend one 2-minute CLI session (`--timeout 120`, under `timeout -s TERM 2m`) walking the baseline and every command shape the plan uses that you haven't used before (`key` values, long waits, tab hooks), touching only the run's own test data, then stop it. It finds the harness bugs that would otherwise burn the real run: sign-in redirects that aren't allowed, controls that only appear on hover, sheets still animating when you click, and labels a described tap won't find.

Run each probe as a few commands, then judge it from evidence, not from the screen alone:

- **Judge from the server, not the screen.** The screen and the browser can both be wrong: a save the browser reports as aborted may have committed, and a second DELETE from a double click may show only in the request log while the screen looks fine. Every exactly-once and never-lost verdict quotes the server's records or `requests`, not a screenshot. Toasts vanish before the next CLI screenshot, about 1–2 s later: take the screenshot as the very next command, and say so when it didn't catch the toast.
- **Count by ids, not by time.** Read the server's state through the app's API, or its request log when you run the server. `revyl device requests --no-follow --json` shows that requests happened, with status and origin, but on the web it has no method and can reduce paths to `/:segment/:segment`, so it can't tell a create from a list refresh. Client and server clocks disagree, so match records and runs by their ids and the run's prefix, never by a time window.
- **State settles in stages.** A status turns terminal, then a device is released, then a recording is attached. Poll the exact field you're judging, every few seconds up to a stated bound (30 s is a good default), before you call something a finding.
- **The tripwire is a check, not a filter.** The CLI can't block a request. Match the specific routes that start paid work, not every POST: some POSTs only read (resolve, search, validate). After every step that could reach a forbidden route, read `requests`; if one fired, or a paid start went past the budget, stop the session, cancel the run (`revyl test cancel`, `revyl workflow cancel`), and report it. For a run budget, read the run ids from the server's history for the record under test before and after every Run, and cancel any id beyond the allowed count before the next step: `[ "$(runs | wc -l)" -gt "$ALLOWED" ] && cancel_extras`.
- **Screen checks** use `revyl device validation "<what must be visible>"`, which prints `{success, step_output: {validation_result, status, status_reason, reasoning}}` and exits non-zero unless it passed. `validation_result` `true` held, `false` is a finding to judge (quote `status_reason`; when it's empty, `reasoning`, or after a corrective action the `reasoning` of the last entry in `step_output.reflections`); a non-zero exit with no `validation_result` (`step_failed`, `validation_result_missing`) is inconclusive. With `--json`, the verdict is `.step_output.validation_result` (true or false). A failed validation exits 1 and prints its JSON again with the error, so capture stdout on its own and never run the script under `set -e`. A failed check is not the end of the run: carry on with the next probe.
- **Harness rules:** guards for `instruction` steps and shared lists, settle and hover handling, `uncertain` steps and dev-tool overlays are in [references/harness.md](references/harness.md). Read it before the first run.
- **Evidence:** `revyl device screenshot --out .verify/chaos/<run-id>/<NN>-<probe>.png` at each decisive moment; `record` on iOS and Android for timing bugs; `logs` and `perf` when the app misbehaves; `revyl device report --session-id <id> --json` afterwards for every step and its reasoning.

Read every screenshot before you judge a probe. A described tap can land on a look-alike, and a probe whose screenshot doesn't show the state you expected is inconclusive until you know why.

A run script keeps all this honest: cleanup in an `EXIT` trap that tolerates its own errors and runs on `TERM` and `INT` too, no `set -e`, and a hard stop with `timeout -s TERM 20m`. [references/run-script.md](references/run-script.md) has a complete example. Check `stopped: true` in `stop`'s output, and repeat the stop once if it isn't.

## 5. Judge every probe

Mark each probe **ok** (every invariant held, with evidence), **finding** (an invariant broke: say which and quote the evidence), or **inconclusive** (the probe couldn't run as designed, or the harness may explain what you saw). Before you call something a finding, rule out the harness with the checks in [references/harness.md](references/harness.md).

Rate each finding S1 (critical: data loss, a leak, money moved twice, a user locked out) to S4 (cosmetic); [references/report.md](references/report.md) has the full severity table with examples.

Reproduce every S1 and S2 finding once more, with that probe alone, in a fresh session, before you report it. That session may also redo probes whose first run was inconclusive because of the harness, and the report says so. Likewise a run the harness cut short (a lost session, a script bug) may be rerun once for the probes that didn't run; keep both session links. Before that rerun, dry-run the fixed script locally against the same pages. Never plan to adopt paid work started by an attempt that is exiting: its `EXIT` trap will cancel it. Report it and say "reproduced 2 of 2" or "1 of 2". Don't rerun anything else: every step is billed.

The verdict:

- **FAIL:** any S1 or S2 finding.
- **PASS:** the baseline passed, most probes ran, and no finding is above S3. Findings at S3 and S4 are listed, not hidden.
- **INCONCLUSIVE:** the baseline couldn't run (the environment doesn't run the change yet, such as `screen_ax_unsupported`; sign-in; nothing reachable; a session that wouldn't start twice; a plan refusal), or most probes were inconclusive.

## 6. Clean up, confirm the end, and report

1. Confirm the cleanup deleted every prefixed record and the run's web app, every run you started is terminal, and the session ended: `revyl device report --session-id <id> --json` reads it without opening anything.
2. Report with the verdict block and findings table in [references/report.md](references/report.md), and attach the decisive screenshots. Artifacts stay under `.verify/chaos/<run-id>/`, which is gitignored.
3. Hand back the result page by [references/revyl-artifact.md](references/revyl-artifact.md): the findings table (finding, severity, probe, what happened, the step that shows it) or one line `No findings.`; every probe and its result inside `<details>`, with the decisive screenshots. On the kit page, finding ids and severities go in rows with `inline-reason`, and the probes become the bound table of validations.

List what the CLI can't do yet under "Not covered" (offline, a return to the first tab, hover, file pickers and more; see [references/harness.md](references/harness.md)), and don't reach for another tool to fake it.

## More

- `revyl device <command> --help` documents every command and flag.
- /verify proves a change works; /chaos tries to break a flow. Run /verify first when both apply.
- For an attack suite that must run unattended in CI, run the same `revyl` commands in a CI step, or save the probes as a Revyl test and run it with `revyl test run` or `revyl workflow run`.
