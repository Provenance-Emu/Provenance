# Variations

Change one thing per attempt, at most three attempts after the first, and pick what the report or the code points to. Don't spend one on something the report rules out. Every command passes `--session-id "$SID" --json --intent "…"`.

| Change | How |
| --- | --- |
| Timing | No pause between steps, or a wait at the step the report lingers on (`revyl device wait --duration-ms <ms>`, at most 5000 on web; `sleep` plus a 500 ms `wait` keep-alive for longer). Watch longer after the trigger |
| State | Relaunch the app (`kill-app`, then `launch`), reinstall clean (`revyl device install --clean`), start a fresh session, or shape the data like the reporter's |
| Device | The other OS version or model the report allows (a new session with `--device-model`, `--os-version`); `set-orientation landscape`; `set-appearance dark`; `set-font-size`; `--locale` on start; `permissions set` to deny or allow what the flow asks for |
| Account | The reporter's role, or a user with more or less data (another session profile) |
| Input | The reporter's exact text: long, empty, emoji, another language, pasted rather than typed |
| Network position | iOS and Android: `revyl device set-location`; a server on this machine through `revyl device tunnel <port>` |

A new device or account means a new session: stop the current one first (check `stopped: true`), since one session runs at a time.
