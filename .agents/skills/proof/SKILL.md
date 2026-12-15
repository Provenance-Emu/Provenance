---
name: proof
description: Use on "/proof", "prove my change", "prove this PR", "proof for this PR", "/proof quick" or "/proof --only verify,chaos". The top-level prove-my-change command. It reads the current change (the branch's diff or its pull request), plans which revstack skills it needs (/verify always; /chaos, /repro, /matrix, /perf or /explore when the diff calls for them), states the plan and a device-minute budget before anything billed, runs each skill by its own instructions one session at a time (reusing finished runs of the same change), and publishes one proof page as a Revyl artifact in the person's organization (or a self-contained HTML file when the CLI or backend can't) with an overall PASS, FAIL or INCONCLUSIVE verdict, each skill's checks bound to its session reports, one Not covered list, and a short Markdown summary for the pull request. Everything is collected with the revyl CLI and redacted, and it never upgrades a verdict.
metadata:
  internal: true
---

# /proof

One command to prove a change. /proof reads the diff, decides which revstack skills the change needs, runs them within a budget it states up front, and publishes one proof page a reviewer can trust without rerunning anything: the overall verdict first, then what each skill checked with the evidence behind it, and everything that wasn't covered.

/proof plans, budgets, collects and builds the page. The checking itself is done by each skill, by its own instructions. Pass `--json` and `--intent "<what this step is for>"` on every `revyl` call. On a non-zero exit, `device` and `app` commands may print the reason only on stderr, so read both.

## What invoking /proof authorizes, and what it never does

- **The sessions in the stated plan, and no more.** Invoking /proof is the go-ahead for the plan it prints: by default at most 3 skills and 45 device-minutes, one session at a time, each skill within its own bounds. A bigger plan, a fourth skill, or more minutes needs the person's word first. Reading finished sessions starts nothing and bills nothing.
- **Each skill keeps its own rules.** A skill /proof runs follows its own SKILL.md, including what it authorizes and never does (production stays view-only, test data carries the run's prefix and is deleted). /proof never copies a skill's method or loosens it.
- **Publishes inside the person's organization, and posts only on their word.** It publishes the page as a Revyl artifact, which only members of the person's Revyl organization can open, and hands back its link and the summary. It comments on the pull request only when the person says so ("post it"), and it never makes a session public (`revyl session share` without `--private`, or `revyl session publish`) unless they ask for that too: a public link discloses the whole session report.
- **Never upgrades a verdict.** A skill's verdict reaches the page as the skill gave it or weaker; an INCONCLUSIVE stays INCONCLUSIVE whatever the screenshots look like. A run that only acted or took screenshots is never a PASS.
- **Redacts before anything leaves this machine.** Emails, tokens, keys, sign-in links, signed URLs and private preview hosts are masked in text, screenshots and clips ([references/redaction.md](references/redaction.md)). A signed media link is never embedded, quoted or captured into a page.

## 1. Read the change

- **`/proof`, `/proof quick`, `/proof --only …`:** the current change. Read it: `git status`, `git diff`, and on a branch `git diff $(git merge-base HEAD origin/main)`, or the branch's open pull request. Read the description and any linked issue: a "fixes <bug>" claim matters for the plan. Write the change down as `<base>..<head>` (short shas) or the pull request number.
- **`/proof <pull request>`:** that pull request's change.
- **`/proof <session id | run>`:** prove that one finished session or revstack run (`.verify/<skill>/<run-id>/`) as it stands: plan nothing, run nothing, and build the page from it with a single skill section.

If the diff touches nothing a user can reach (only docs, tests, CI or infrastructure), stop before any session: **Verdict: INCONCLUSIVE**: the change has nothing to prove on a device, with the diff.

## 2. Plan, and state the budget before anything billed

[references/plan.md](references/plan.md) has the signals for each skill, the reuse rules, the minute estimates and the plan block. In short:

| Skill | When |
| --- | --- |
| /verify | Always |
| /chaos | The change touches a flow that writes records, handles sign-in, permissions, money or paid work, or has concurrency (double submits, tabs, retries, background jobs) |
| /repro | The pull request or its issue claims to fix a bug: show the bug is gone on this build, and still present on the base when that's cheap |
| /matrix | Mobile UI or layout changes |
| /perf | Mobile build, startup or dependency changes, or anything performance-sensitive |
| /explore | New screens or changed navigation |

- `/proof quick` plans /verify only. `/proof --only verify,chaos` plans exactly those. A skill the person names that the signals don't call for still runs; say so.
- Rank by risk and keep the default cap of 3 skills and 45 device-minutes. A skill that doesn't fit goes in the plan as "not run: over budget", and the person can ask for it.
- Look for finished runs of the same change before planning sessions: in this conversation and under `.verify/`. A run counts only when it names this change's head commit, or a deploy or build that contains it. A reused run costs nothing and says so.

Print the plan block, with one line of reason per skill, before the first billed session. Then go on without waiting, unless the plan needs the person's word.

## 3. Run each skill by its own instructions

- Run the planned skills one at a time, /verify first, each by its own SKILL.md as installed beside /proof. Don't restate or shortcut its method; give it the change, the environment /verify chose, and its share of the budget.
- One session at a time across the whole plan. Keep a running total of device-minutes from each skill's session reports; when the next skill can't fit, it's "not run: budget spent".
- A planned skill that isn't installed is **INCONCLUSIVE: not installed**. A skill that stops early keeps the verdict it gave.
- Record for each skill its verdict line, its checks, findings with how many times each reproduced (`N of M`), and every session id, test execution and exploration run it started.

## 4. Collect, redact, and build one page

1. **Collect** each skill's evidence with the CLI ([references/collect.md](references/collect.md)): the session report, the validator's screenshot for each check, a short clip, and the logs and requests behind a claim. Give every piece an id (`E1`, `E2`, …) with its session, step and command. A claim with no evidence goes under Not covered.
2. **Redact** every text field, screenshot and clip, then run the leak check ([references/redaction.md](references/redaction.md)). A page that fails it doesn't leave this machine.
3. **The overall verdict:**
   - **FAIL** when any skill FAILs on the change: a check about the change came out false, or a finding the change caused.
   - **PASS** only when every planned skill PASSes (for /repro, the bug no longer reproduces on this build).
   - **INCONCLUSIVE** otherwise: a skill inconclusive, not installed, or not run for budget.

   A finding that also happens on the base, or that sits in code the change doesn't touch, is reported with its evidence but doesn't fail the change; say which and why.
4. **Build** the page and the summary ([references/page.md](references/page.md)), terse by rule: at most about 150 words of visible prose outside tables and captions, and a summary of 6 lines or fewer. By default the page is a Revyl artifact in the person's organization: a plain page with the runs' numbers as a snapshot, or, when `revyl artifact check` shows the backend validates, a kit page whose numbers bind to read-only queries Revyl runs on the session reports; either is previewed, leak-checked and published with `revyl artifact push`, by the procedure every revstack skill shares ([references/revyl-artifact.md](references/revyl-artifact.md)); [references/page.md](references/page.md) adds /proof's own layout. The skills /proof runs don't publish pages of their own. It leads with the verdict and a title, one line of what changed and what was proven, one line per skill, a table of the checks, one-line Skipped and Not covered lines, the session, and an action for the next question. When the CLI has no `revyl artifact` or a push fails for a reason you can't fix, build the self-contained HTML page instead and say why in one line. Cut words, never evidence.

## 5. Hand it back, and post only when asked

Hand back the artifact's link (or `.verify/proof/<run-id>/proof.html`) and `summary.md`, with the overall verdict line in your reply and who can open the page: members of the person's Revyl organization. When the person says to post it, comment the summary on the pull request; the artifact link opens for reviewers in that organization. Images in a comment need a public URL: use `revyl session publish` only when the person agreed that the session becomes public, and say which session in the comment.

## More

- Each skill also runs on its own: /verify proves a change works, /chaos tries to break a flow, /repro reproduces a bug, /matrix runs a flow across devices, /perf compares a build with a baseline, /explore maps an app. /proof runs the ones a change needs and puts their evidence in one place.
- `revyl <command> --help` documents every command and flag the CLI ships.
