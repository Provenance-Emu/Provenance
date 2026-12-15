# Reading a bug report's evidence

Fill the claim's gaps from what the report links to before you start a session. None of these commands opens a session.

| The report is | Read it with |
| --- | --- |
| A failed Revyl test run | `revyl run summary <task-id> --json` (the steps and the one that failed), `revyl run logs <task-id> --level warn,error` (what the app said), `revyl run network <task-id> --failed` (failed requests, iOS), and `revyl test report <test> --json` |
| A Revyl device session | `revyl device report --session-id <id> --json` (device, OS, build, the steps and their reasoning) and `revyl session download <id> --no-clips --json` (`timeline.json` with each action's video timestamps) |
| A Revyl workflow run | `revyl workflow report <workflow> --json`, then each failed test's task id into the row above |
| An issue, a Slack message or plain steps | The text and its screenshots, then the code the steps touch: the component that renders the wrong state, the query or request behind it, and what refreshes it |

From the code, look for:

- **The trigger:** the exact action that writes the bad state.
- **How long it should last:** a cache lifetime, a polling interval, a refetch on focus. This sets how long you watch after the trigger.
- **What clears it:** a reload, a refetch, navigating away. A bug that only a reload clears is different from one that clears in a few seconds.
