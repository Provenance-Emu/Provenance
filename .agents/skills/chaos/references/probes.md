# Probes

The attack themes /chaos picks from, with the CLI command for each and the invariant it tests. [SKILL.md](../SKILL.md) §3 says how to choose 5 to 8.

| Probe | The attack | With the CLI | Invariant it tests |
| --- | --- | --- | --- |
| Baseline | Run the happy path once | Steps, then `validation` | The flow works at all; if not, stop: INCONCLUSIVE |
| Double click | Two clicks on the submit, as fast as a hand does | `double-tap --target "<the submit button>"` | Exactly once |
| Slow re-click | Click again 1 to 2 s later, when nothing seemed to happen | `tap --x <x> --y <y>` at the point the last tap reported | Exactly once; no click falls through to what's underneath once a dialog closes |
| Reload mid-operation | Reload right after submitting | Web: `navigate --url <the current page>`. iOS, Android: `kill-app`, then `launch` | Never silently lost; consistent |
| Close the tab or kill the app mid-operation | Leave for good while the request runs | Web: `stop --session-id <id>` right after the submit. iOS, Android: `kill-app` right after | Released, within a stated time; no half-created record |
| Back mid-operation | Go back during or right after the operation | Android: `back`. iOS: `swipe` from the left edge | Consistent; no blank or broken screen |
| Rotate, theme, text size mid-form | Change the device under a half-filled form | `set-orientation`, `set-appearance`, `set-font-size`, `a11y` (iOS, Android) | Never silently lost; input kept |
| Permission or notification mid-flow | Revoke a permission or deliver a push while the flow runs | `permissions`, `push` (iOS, Android) | Recoverable; the app explains what it needs |
| Bad input | Whitespace only, 300+ characters, markup, emoji, quotes, a duplicate name | `type --target … --text "<input>"` | Rejected with a message, or stored and shown as text |
| Cancel mid-run | Close the dialog, press Escape or Cancel while the request runs | `key Escape`, or `tap` Cancel | No half-created record; the UI says what happened |
| Interrupt a CLI command | Ctrl-C mid-upload or mid-run | `timeout -s INT <seconds> <command>` in the foreground; a background job started by a script ignores SIGINT, so `kill -INT $!` does nothing | Never silently lost; a rerun resumes or says exactly what to do |
| Stale link | Open a deleted, never-existing or other account's record | `navigate --url <link>` | Contained: a clear not-found, never an empty page or someone else's data |

## Command notes

`key` takes named keys (Enter, Escape, Tab, Backspace, Delete, Space, arrows, Home, End, PageUp, PageDown) or a modified ASCII letter or digit (`Alt+Shift+O`). F-keys and bare punctuation are refused ("invalid key").

Each CLI call is a round trip of about a second, so two separate `tap` calls are a slow re-click, never a double click; use `double-tap` for that.

## A second tab

A tab the page opens with `window.open` shares the sign-in and becomes the active tab, and the CLI has no way back to the first tab. Opening or closing a tab *while* a CLI command runs fails the whole session (`stale_target` / `protocol_error`). Open it from a page hook that fires at least 400 ms after the triggering command returns, run the tab-B probes last, and never call `window.close`. A stale first tab returning to the front stays under "Not covered".
