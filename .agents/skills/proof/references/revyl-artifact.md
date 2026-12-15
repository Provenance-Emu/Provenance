# The result page: a Revyl artifact

<!-- Shared by every revstack skill. The source is docs/revyl-artifact.md in the revstack repository; scripts/sync-shared.mjs copies it into each skill's references/, so edit the source, not a copy. -->

After the verdict block, the skill hands back its result as one page a reviewer can open in Revyl: an artifact in the person's organization, built from what the `revyl` CLI returned. The verdict block in the reply stays exactly as the skill writes it; the page adds one line under it.

## When

- **By default,** once the run has a verdict and every session it started has ended. Skip the page when the person asks for the Markdown only, and when /proof runs the skill: /proof builds one page for every skill it ran.
- **It publishes inside the person's organization.** Every member can open the link, nobody outside it can, and there is no public link. Publishing is the only write: the page never posts anywhere, and a later run pushes a new revision of the same folder rather than a new artifact.

## Which form

Build the plain page first, then run `revyl artifact check` on its folder. The result picks the form:

| What you find | Form | Line under the verdict |
| --- | --- | --- |
| `check` exits 0 (`pass` or `repaired`): this backend validates pages | **Kit page**: the same page with bound queries ([below](#the-kit-page-when-the-backend-validates)) | `Page: <artifact link> (your Revyl organization)` |
| `check` exits 69, `error_code` `validation_unavailable` | **Plain page**, pushed as it is | `Page: <artifact link> (your Revyl organization; a snapshot)` |
| `revyl artifact --help` fails, or `push` fails for a reason you can't fix | **Local file**: the plain page saved as `$OUT/result.html` | `Page: <path> (local: <the reason, in a few words>)` |

A `check` that rejects a kit page is never a reason to fall back: fix every error it names and check again.

## Terse by rule

- **Order:** a title; one line that starts with the verdict and says what was checked; one line per check (a table is fine); evidence collapsed in `<details>`; one `Not covered:` line; the session line; the snapshot line on a plain page; one follow-up button.
- **At most about 120 words of visible prose** outside tables, `<details>` and captions. Every line is a verdict, a check, a reason or a gap. Cut words, never evidence: a check keeps its evidence, and every gap stays in Not covered.

```bash
python3 - "$PAGE" <<'PY'
import re, sys
s = open(sys.argv[1]).read()
for tag in ("style", "table", "rv-table", "details", "figcaption", "footer", "title"):
    s = re.sub(rf"<{tag}\b.*?</{tag}>", " ", s, flags=re.S)
print(len(re.sub(r"<[^>]+>", " ", s).split()), "words of visible prose (budget about 120)")
PY
```

## The folder

Under the run's own folder (`$OUT`, such as `.verify/<skill>/<run-id>`):

```
$OUT/artifact/
  manifest.json            {"title": "<one plain phrase>", "frames": [{"id": "<frame id>", "title": "Result"}]}
  frames/<frame id>.html   the page: body content and one <style> block, no <html>, <head> or <body>
```

The frame id is a new UUID (`FRAME=$(python3 -c 'import uuid; print(uuid.uuid4())')`): `push` refuses one that isn't.

## The plain page

Revyl renders every frame inside its own page shell, so a plain page already gets Revyl's fonts, colours and light and dark mode. Style with the shell's `var(--rv-*)` tokens, never literal colours, and the page reads as Revyl's own.

### Evidence comes from the CLI

- **Numbers are a snapshot.** Write them from the JSON the run saved: `revyl device report --session-id <id> --json` gives `validations_passed`, `total_validations`, `duration_seconds`, `platform`, `session_status`, `report_url` and `steps[]` (`execution_order`, `step_type`, `step_description`, `effective_status`, `status_reason`); each `revyl device validation` JSON gives its verdict and reason. Never type a number you didn't read from a file the run saved.
- **Say it's a snapshot:** `Snapshot taken <UTC time> from session <session id>.` The session's live report stays in Revyl: write its `report_url` as text in `<code>`.
- **Screenshots, at most 4, only the decisive ones:** `revyl device screenshot --out` (or `revyl computer screenshot`), masked (see the leak check), scaled to 640 pixels wide as JPEG, and shown as a CSS background from a `data:image` URI inside `<details>`. Keep the frame under 1 MiB.

```bash
ffmpeg -loglevel error -y -i "$OUT/check-1.masked.png" -vf scale=640:-2 -q:v 6 "$OUT/check-1.jpg"
printf 'data:image/jpeg;base64,'; base64 < "$OUT/check-1.jpg" | tr -d '\n'
```

### What a plain frame may hold

Revyl checks every frame on push, validator or not, and refuses the whole push (`unsafe_html`, `frame_too_large`) when one breaks a rule:

| Allowed | Refused |
| --- | --- |
| Text, headings, lists, tables, `<details>`, `<code>`, inline `<svg>` | `<img>`, `<picture>`, `<video>`, `<audio>`, `<script>`, `<iframe>`, `<form>`, `<link>`, `<meta>` |
| One `<style>` block and `style` attributes with `var(--rv-*)` tokens | `@import`, and any `url()` that isn't a `data:image` URI |
| `url(data:image/…)` backgrounds | `src` or `href` other than `#fragment` or `data:image`, so no links out |
| `<button data-rv-action="ask_follow_up">`: Revyl shows it where it can run it | `on…` event handlers; frames over 1 MiB |

While the backend can't validate, the CLI also refuses kit elements (`<rv-…>`) and `queries.json` files: those belong to the kit page.

### The frame

`frames/$FRAME.html`, the shape every skill starts from:

```html
<style>
.verdict { font-weight: 600; } .pass { color: var(--rv-status-complete); } .fail { color: var(--rv-status-danger); } .inconclusive { color: var(--rv-status-pending); }
table { border-collapse: collapse; width: 100%; margin: var(--rv-space-3) 0; font-size: var(--rv-text-sm); }
th, td { text-align: left; padding: var(--rv-space-2) var(--rv-space-3); border-bottom: 1px solid var(--rv-border); vertical-align: top; }
th { color: var(--rv-text-muted); font-weight: 500; }
details { margin: var(--rv-space-3) 0; } summary { cursor: pointer; color: var(--rv-text-muted); }
.muted { color: var(--rv-text-muted); font-size: var(--rv-text-sm); }
.shot { width: 100%; max-width: 640px; background: center / contain no-repeat; border: 1px solid var(--rv-border); border-radius: var(--rv-radius-md); }
button[data-rv-action] { margin-top: var(--rv-space-3); padding: 6px 12px; font: inherit; color: var(--rv-text); background: var(--rv-surface-muted); border: 1px solid var(--rv-border); border-radius: 999px; cursor: pointer; }
footer { margin-top: var(--rv-space-5); color: var(--rv-text-muted); font-size: var(--rv-text-xs); display: flex; gap: 6px; align-items: center; }
</style>
<h1><what was checked, 12 words or fewer></h1>
<p><strong class="verdict pass">PASS.</strong> <what was checked>: 3 of 3 checks passed in 2m 10s on web.</p>
<table><tr><th>Step</th><th>Check</th><th>Status</th></tr>
<tr><td>6</td><td><the validation's text></td><td>passed</td></tr></table>
<details><summary>Evidence</summary>
<figure><div class="shot" role="img" aria-label="<what the screenshot shows>" style="aspect-ratio: 640 / 400; background-image: url(data:image/jpeg;base64,…)"></div><figcaption>Step 6</figcaption></figure>
</details>
<p class="muted">Not covered: <the main gaps, in a few words>.</p>
<p class="muted">Snapshot taken <UTC time> from session <session id>. Live report: <code><report_url></code></p>
<button data-rv-action="ask_follow_up"><the reader's next question></button>
<footer><svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512" width="14" height="14" aria-hidden="true"><rect width="512" height="512" rx="96" fill="#252041"/><g fill="#DDD7FF"><path d="M219 117 80 256l139 139 37-37-102-102 102-102z"/><path d="m293 117 139 139-139 139-37-37 102-102-102-102z"/><path d="m256 191 65 65-65 65-65-65z"/></g></svg>Checked with Revyl</footer>
```

Write the verdict word as the skill gave it (PASS, FAIL, INCONCLUSIVE, REPRODUCED, NOT REPRODUCED) with its class. Each skill's own rows, such as findings or cells, go where its SKILL.md says. The footer mark is Revyl's logo; keep its paths and colours as they are.

### Preview and publish

```bash
export REVYL_AGENT="<your agent's name>"   # attributes the revision
revyl artifact check "$OUT/artifact" --json --intent "<skill>: can this backend validate"  # exit 0 or 69 picks the form
revyl artifact preview "$OUT/artifact" --offline --json --intent "<skill>: preview the page"  # writes .revyl-artifact-preview.html
```

Open the preview and look at it: every table rendered, every screenshot masked, nothing cut off. Run the leak check below on the folder. Then publish and print the link:

```bash
revyl artifact push "$OUT/artifact" --json --intent "<skill>: publish the page"   # prints artifact_id
revyl artifact link <artifact id> --json
```

Push changes nothing when Revyl refuses the frame; fix what it names and push again.

## The kit page (when the backend validates)

When `check` exits 0, upgrade the same page: numbers bind to read-only queries Revyl runs as the person and freezes into the page, so they are its own record rather than a snapshot. Add `frames/$FRAME.queries.json`:

```json
{
  "run": {"tool": "reports.inspect", "arguments": {"reference_id": "<session id>", "id_kind": "session", "section": "overview"}, "pick": "items.0.value"},
  "steps": {"tool": "sessions.report", "arguments": {"session_id": "<session id>"}, "pick": "steps"}
}
```

One pair per session; name the second pair `run2`, `steps2`. `run` has the same fields as the device report's top level; `steps` one row per step. For anything else, learn the shape with `revyl tools describe <tool> --json` and `revyl tools call <tool> -`, and bind only fields you saw. Then change the frame:

- **Every number binds:** `<rv-value query="run" field="validations_passed"></rv-value>`, `fmt="duration"` for `duration_seconds`, `fmt="text"` for text; the checks table becomes `<rv-table query="steps" where="step_type=validation" columns="execution_order:int,step_description,effective_status" labels="Step,Check,Status"></rv-table>`. A number only this machine measured goes in an element with `inline-reason="<where it was measured>"`, never in the title or the first line.
- **Identifiers with digits** (a pull request number, a finding id such as F1, a severity such as S2) go in an element with `inline-reason="…"`.
- **Pick narrowly:** never a field that holds a media link (`video_url`, `hardware_metrics_url`). Table columns are top-level fields; a dotted column passes the check but doesn't render.
- **No screenshots, no snapshot line, no literal colours:** the session line becomes `Session <rv-value query="run" field="session_id" fmt="text"></rv-value>; screenshots and video are in its Revyl report.`, and the button becomes `<rv-action do="ask_follow_up" variant="primary">…</rv-action>`.

Run `check` until it passes, `preview` without `--offline` (it binds the captured values), the leak check, then `push`, which runs the same check again.

## The local file (last resort)

`$OUT/result.html`: the plain frame, without its follow-up button, inside a page that defines the tokens it uses, so it opens anywhere with no requests:

```html
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title><title></title>
<style>
:root { --rv-text: #17151f; --rv-text-muted: #6b6878; --rv-border: #e4e2ea; --rv-surface-muted: #f4f3f7; --rv-status-complete: #0a7d3b; --rv-status-danger: #b42318; --rv-status-pending: #8a6100;
  --rv-space-2: 8px; --rv-space-3: 12px; --rv-space-5: 24px; --rv-radius-md: 8px; --rv-text-sm: 13px; --rv-text-xs: 12px; }
@media (prefers-color-scheme: dark) { :root { --rv-text: #eeedf2; --rv-text-muted: #9c99a8; --rv-border: #2c2a35; --rv-surface-muted: #1d1c23; } body { background: #111015; } }
body { font: 15px/1.5 system-ui, sans-serif; color: var(--rv-text); max-width: 860px; margin: 2rem auto; padding: 0 1rem; }
</style></head><body>
<!-- the frame's HTML, unchanged -->
</body></html>
```

## The leak check

A page gets forwarded. Before anything leaves this machine, mask what doesn't belong on it: emails, tokens and keys, sign-in or signed links (any `download_url`, any URL with `token=`, `code=`, `sig=`, `Signature=` or `Expires=`), private preview hosts, and customer data that isn't the run's own prefixed test data. The session's `report_url` stays: only members of its organization can open it. Open every screenshot you embed, and box out an email, a URL bar with a private host, or a token, with `ffmpeg -vf "drawbox=x=…:y=…:w=…:h=…:color=black:t=fill"`.

Then run this on the folder and the local file. Any hit stops the push and the hand-off until it's fixed:

```bash
for f in "$OUT/result.html" "$OUT"/artifact/manifest.json "$OUT"/artifact/frames/* "$OUT/artifact/.revyl-artifact-preview.html"; do
  [ -f "$f" ] || continue
  sed -E 's#data:[a-z]+/[a-z0-9.+-]+;base64,[A-Za-z0-9+/=]+#data:…#g' "$f" | grep -n -E \
    -e '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}' \
    -e 'X-Amz-|Signature=|[?&](token|code|sig|Expires)=' \
    -e 'eyJ[A-Za-z0-9_-]{8,}\.' -e '(^|[^A-Za-z0-9_])(sk|ghp|gho|rvl|pk)_[A-Za-z0-9]{16,}' \
    -e 's3\.amazonaws\.com|storage\.googleapis\.com|cloudfront\.net' \
    ${PRIVATE_HOST:+-e "$PRIVATE_HOST"} && echo "LEAK in $f"
done
```

Set `PRIVATE_HOST` to the target's hostname when it isn't public.
