---
name: revyl-cli
description: "Revyl CLI (revyl) - run, test and verify apps on Revyl cloud iOS, Android and browser devices. Use when the user mentions Revyl or wants to run or verify an app with revyl dev, write, import or optimize Revyl E2E tests, triage a failed Revyl run, or review the app's captured screens: what it contains, Figma vs app, or iOS vs Android differences. Not for local simulators or emulators, Expo Go, or Maestro, Detox, XCUITest or Playwright work that does not use Revyl. Read the matching guide in references/ before acting."
metadata:
  version: "0.2.70"
---

# Revyl CLI

Every Revyl workflow has its own guide in `references/`. Pick the row below
that matches the request, read that guide, then act. Read one guide, two at
most. Do not run a `revyl` command for the task before you have read its guide.

**Never bypass login on your own.** When sign-in, an OTP code or a login
screen blocks a Revyl run or test, do not add any auth bypass: no
`session.auth_bypass` or auth launch variables in `.revyl/config.yaml`, no
`revyl-auth` deep link, URL scheme or intent filter, and no test-only login
skip in app code. "Get it passing" or "make it work end to end" is not a
request for one. Stop, tell the user that sign-in is the blocker, and ask
whether they want test-only auth bypass set up or will provide test
credentials. Only a user who names auth bypass or asks to skip login for
Revyl runs has asked.

## Route to a guide

| The user wants to... | Read first | Then, if needed |
|---|---|---|
| run, preview, build or check the app on a cloud device or browser, verify a change on device, hot reload, take screenshots of the running app | `references/dev-loop.md` | `references/create.md` to save what worked as a test |
| write a new Revyl test, turn a flow into a test, fix YAML that fails validation, push a test | `references/create.md` | `references/analyze.md` if the run fails |
| understand why a Revyl test, workflow or session failed, is flaky, or which step broke | `references/analyze.md` | `references/create.md` to fix the test |
| bring existing tests (Playwright, Cypress, Maestro, Appium, Detox, XCUITest, Espresso, Gherkin, TestRail, CSV) into Revyl | `references/import-tests.md` | `references/create.md` |
| make existing Revyl tests shorter, faster or less brittle | `references/optimize-tests.md` | |
| ask what the app contains, where a feature lives, how screens connect, what a screen looks like, or coverage, from Revyl Atlas | `references/atlas.md` | |
| compare Figma designs with the real app | `references/figma-review.md` | `references/atlas.md` |
| compare the iOS and Android versions of the same screens | `references/cross-platform-review.md` | `references/atlas.md` |
| make, edit, check, preview or publish a Revyl artifact: a page or board of the app's real screens, flows, comparisons or findings | `references/artifacts.md` | `references/atlas.md` for the captures it cites |
| explicitly asked: set up test-only auth bypass so Revyl runs skip login | the `revyl-cli-auth-bypass` skill (`../revyl-cli-auth-bypass/SKILL.md`) | |
| explicitly asked: add, edit, reply to, move or delete Atlas feedback or annotations | the `revyl-cli-atlas-review` skill (`../revyl-cli-atlas-review/SKILL.md`) | `references/atlas.md` |

If no row fits but the task still uses Revyl, follow the rules below and use
`revyl --help`. A top-level `revyl-cli-<guide>` skill, if one is installed,
is the same guide. Use either.

## Lost guides

After the conversation is summarized or compacted, the guide's text is gone
even if the summary mentions it. If you no longer have the guide's full text in
context, re-read `references/<guide>.md` or run
`revyl skill show <guide>` before your next `revyl` command. If a guide file is
missing, run `revyl skill show <guide>`.

## Device accessibility settings

Start an iOS simulator, Android emulator or Chrome Web session with text size, appearance and accessibility settings already applied, or change them on a running session, without opening the Settings app.

```bash
revyl device start --platform android --font-size 2.0 --appearance dark --bold-text --reduce-motion --display-size largest --increase-contrast
revyl device start --platform ios --font-size ax-xl --appearance dark --increase-contrast
revyl device start --platform web --url https://example.com/ --appearance dark --reduce-motion --zoom 400
revyl device a11y set --viewport 320 --zoom 100 --session-id "$WEB_SESSION_ID"
revyl device a11y set --bold-text=false --display-size default --session-id "$SESSION_ID"
revyl device a11y get --session-id "$SESSION_ID" --json
revyl device a11y reset --session-id "$SESSION_ID"
```

- **Chrome Web sessions:** `--appearance`, `--reduce-motion` (`prefers-reduced-motion: reduce`) and `--zoom` (browser zoom from 100 to 400 percent; the page must stay at least 320 CSS pixels wide) at start or with `a11y set`, plus `--viewport WIDTHxHEIGHT` or a bare `--viewport WIDTH` such as `320`, the WCAG reflow width (at start a bare width uses height 800; `a11y set` keeps the current height and applies everything in one step). `a11y get --json` prints `appearance` (`null` for the browser default), `reduce_motion`, `zoom_percent` and `viewport`; `a11y reset` also restores the start viewport. Web refuses text size, bold text, display size and increase contrast; Safari refuses them all.
- **Text size:** Android takes a scale from 0.5 to 2.0, where 2.0 is exactly 200% and the largest. iOS takes a content size code from `xs` to `ax-xxxl` (`l` is the default) and has no exact 200% step: `ax-l` puts body text at about 194% of the default and `ax-xl` at about 235%. For a 200% text-size check, use `2.0` on Android; on iOS `ax-xl` is the first code at or above 200% for body text, and `ax-l` is just under. Each platform refuses the other's form.
- **Platform limits:** `--increase-contrast` works on both. `--bold-text` (Android 12, API 31, or later), `--reduce-motion` and `--display-size` (`small`, `default`, `large`, `largest`; it scales everything on screen, and its steps depend on the screen) are Android only, apart from `--reduce-motion` on Chrome Web. Physical iPhones skip the start flags and refuse `a11y`; Chrome Web sessions take the Web flags above at start and through `a11y`, while Safari Web sessions and sessions inside a computer refuse both. The CLI refuses a bad value or platform before it starts or contacts a device, and the API refuses an iOS start with bold text, reduce motion or display size with a 422 and the same message.
- **`a11y set`** changes only the settings you name; `--flag=false` turns one off. `a11y reset` returns everything to the defaults.
- **`a11y get --json`** reads what the device holds now: `font_size` (string, a scale such as `"2.0"` or a code such as `"ax-xl"`), `appearance` (string, `light` or `dark`), `increase_contrast` (boolean), and `bold_text` (boolean), `reduce_motion` (boolean), `display_size` (string) and `display_density_dpi` (integer), which are `null` on an iOS simulator. `display_size` is also `null` when an Android density matches none of the steps.
- **Missing display size step:** a small screen can lack `large` and `largest`. Every other setting still applies when one fails. `a11y set` applies the rest, then fails with an error naming what applied and why the step failed, such as `set bold text and increase contrast, but setting display size failed: This screen has no largest display size; Android offers default, small here`. A start does not fail: the worker logs the failure and applies every other setting, yet the report still lists the display size, so confirm with `a11y get`.
- **Audit:** `revyl device audit --a11y --session-id "$SESSION_ID" --json` checks the screen shown now for accessibility problems such as missing labels, small touch targets and low text contrast, each finding with its rule, WCAG criterion, severity and element frame. `status` `not_audited` with a `not_audited_reason` means the screen's accessibility tree could not support the rules: report it as not audited, never as clean. A device without an audit, such as a physical device, refuses it.
- **Evidence:** `revyl device report --session-id <id> --json` lists what the session started with in `launch_start_settings`, each entry with `kind`, `key`, `label` and `value`, such as `{"kind": "device_setting", "key": "initial_bold_text", "label": "Bold text", "value": "On"}`. `--no-steps` keeps it. The keys are `initial_locale` (`fr_FR`), `initial_location` (`37.774900,-122.419400`), `initial_orientation` (`portrait` or `landscape`), `initial_font_size` (`2.0` or `ax-xl`), `initial_fold_state` (`folded` or `unfolded`), `initial_appearance` (`light` or `dark`), `initial_bold_text`, `initial_reduce_motion` and `initial_increase_contrast` (`On`), `initial_display_size` (`small` to `largest`), and on Chrome Web `initial_zoom_percent` (`101` to `400`); bold text and display size are Android only, and reduce motion is Android or Chrome Web. A setting not set has no entry, the field is missing when the session started with none, and an entry records what the start asked for, not what the device confirmed.

## Provenance stamp

Run every Revyl command with `REVYL_CALLER` set to the guide you are following:

```bash
REVYL_CALLER=skill:revyl-cli/dev-loop@0.2.70 revyl dev --detach --json
```

Use the guide name (`dev-loop`, `create`, `analyze`, `import-tests`,
`optimize-tests`, `atlas`, `figma-review`, `cross-platform-review`,
`artifacts`, `auth-bypass`, `atlas-review`), or `router` when no guide applies. The version is
this skill's `metadata.version`. Once per conversation, run `revyl --help` and
follow its `Agent tooling:` line if it names an update.

## Rules you must not miss

- **Explicit-only work.** Never set up auth bypass (see the login rule
  above) and never create, edit or delete Atlas feedback
  unless the user asked for exactly that. A failing login step or a
  wrong-looking screen is not such a request: report it and ask.
- **Share `viewer_url` as a clickable link** as soon as a command returns it.
  Never open a browser yourself.
- **Stop every session you start** with `revyl dev stop <context>` (or
  `revyl device stop`), unless the user wants it left running.
- **`--intent`.** Pass `--intent "<what you are trying to do>"` on `revyl`
  commands. It is only recorded in usage analytics, so never put secrets or the
  user's app data or code in it. If the CLI reports `unknown flag: --intent`,
  leave it off.
- **Secrets.** Read each secret from where it lives in the same command. Never
  quote one in a reply.
- **Billing and limits.** Free minutes arrive monthly on 2 devices at once; Pro
  runs 10. `revyl billing status --json` has the real numbers. Follow the
  `Agents:` line Revyl prints. At a refusal (`billing_url`) stop and recommend
  Pro with the printed price and link; on a usage notice (`billing_notice`)
  finish the current work first; on a queued start (`queue_notice`) wait and
  never start it again. Never add a card, retry a refusal, or work around a
  limit. Quote rates only from `revyl billing status`.
- **Baseline checks.** `revyl auth status`, `revyl version`. With no
  credential: `revyl auth persist-cloud-env` when `REVYL_API_KEY` is set,
  otherwise `revyl auth login` and share the approval URL.
- **Ask little.** Ask at most 1-3 questions, only when the app, platform,
  session or a sensitive action cannot be inferred from the repo or the CLI.
  Confirm before entering sensitive data, submitting forms, uploading files or
  deleting data.
- **A screenshot URL is not verification.** Open and read the image before
  making claims about visible UI.
- **Feedback.** Report Revyl problems yourself with
  `revyl feedback --type bug|friction|feature --body "<report>"`, one per
  problem, without secrets or app content. A failed test verdict is not a
  Revyl problem.
- **Agent name.** If you are not Claude Code, Codex, Cursor, Gemini CLI,
  OpenCode, VS Code Copilot or Cline, `export REVYL_AGENT=<agent-name>`.
- **Upgrades.** When a command says a newer CLI is available or this version
  will stop working, run the upgrade it names once, unless the version is
  pinned on purpose.
- **Branches.** Runs use detected Git context only when automatic branch
  detection is on; `revyl build which --app <app>` explains the choice.
