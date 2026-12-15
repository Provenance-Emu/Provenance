# Planning the proof

## Signals in the diff

Read the changed files, the pull request description and any linked issue. Each skill below is planned when at least one of its signals holds; write the signal you saw as the skill's reason.

| Skill | Signals | Not a signal |
| --- | --- | --- |
| /verify | Always: it proves the change does what it says for a user | |
| /chaos | A handler that creates, updates or deletes records; sign-in, sign-out, sessions, roles or permissions; payments, credits, invites, emails or anything that starts paid work; tabs, windows, retries, polling, optimistic updates, background jobs, queues or locks | Copy, styling or read-only pages with no state |
| /repro | "fixes", "closes" or "resolves" a bug in the title, the description, the commits or the linked issue; a regression test added for a reported bug | A feature with no bug behind it |
| /matrix | iOS or Android layout, fonts, text size, dark mode, orientation, safe areas or screen-size code; a new mobile screen | Web-only changes (a browser has no device matrix) |
| /perf | Mobile startup, app delegate or `Application` code, a new or upgraded dependency, image or list rendering, caching, bundle or build settings | Server-only changes |
| /explore | A new screen, route, tab or menu entry; changed navigation or deep links | A change inside one existing screen |

Name the flow each skill will use: /verify's checks, /chaos's flow (the riskiest one the diff touches), /repro's bug and its report, /matrix's flow and axes, /perf's flow and baseline, /explore's build and area.

## Finished runs of the same change

Before planning a session, look for a finished run: in this conversation, then under `.verify/` (/verify's files in `.verify/`, and `.verify/chaos/`, `.verify/repro/`, `.verify/matrix/`, `.verify/perf/`, `.verify/explore/`). Reuse one when:

- it names this change's head commit, or a deploy or build whose commit contains it (`git merge-base --is-ancestor <head> <that commit>`);
- it answers the skill's question for this change (a /chaos run on a flow the diff doesn't touch doesn't count);
- its sessions still have reports (`revyl device report --session-id <id> --json` returns them).

A reused run costs 0 minutes. A run whose environment is weaker than the plan's (a different build, a partly rolled-out deploy) is still usable; say how in the skill's section.

## Budget

Estimate each skill from its own bounds, in device-minutes:

| Skill | Estimate |
| --- | --- |
| /verify | About 10 (one session) |
| /chaos | Up to 20 of attacks, plus a 2-minute smoke session and one rerun per S1 or S2 finding |
| /repro | Up to 20, plus a 2-minute smoke session; add one session on the base build when that's cheap |
| /matrix | About 5 per cell, up to 8 cells |
| /perf | About 15: one session per build plus one rerun of a regression |
| /explore | Up to 10 for the exploration, plus one short crash confirmation |

The default plan is at most 3 skills and 45 device-minutes. Keep the riskiest skills: /verify, then the skill whose signal is strongest, then the next. Cut /matrix to fewer cells before dropping it. A plan over the default waits for the person's word; a plan within it goes ahead.

`/proof quick` is /verify only. `/proof --only <skills>` is exactly those skills, still within the default budget unless the person gave a bigger one.

## The plan block

Print it before the first billed session. The page shows the same table with each skill's verdict in place of its runs and minutes.

```markdown
**Plan for <base>..<head>** (<pull request>), budget 45 device-minutes
| Skill | Why (8 words or fewer) | Runs | Minutes |
| --- | --- | --- | --- |
| /verify | Always | New session | ~10 |
| /chaos | Concurrent tab handling in the web runtime | Reuse <run id> | 0 |
| /repro | Claims to fix <bug> | New session | ~20 |
Skipped: /matrix, /perf, /explore — <why, in a few words>
Total: ~30 of 45 device-minutes, one session at a time.
```
