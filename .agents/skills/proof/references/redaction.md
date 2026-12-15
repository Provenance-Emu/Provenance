# Redaction

A proof page gets forwarded. Mask before you build, then check the finished page and summary before anything leaves this machine or is published.

## What to mask

| Kind | Examples | Replace with |
| --- | --- | --- |
| Email addresses | `jane@company.com`, a test account shown in a sidebar | `<email>` |
| Tokens and keys | API keys, bearer tokens, JWTs (`eyJ…`), cookies, session codes, one-time sign-in codes | `<token>` |
| Signed or sign-in links | Any URL with a signature, token, code or expiry in its query (`X-Amz-Signature`, `Signature=`, `token=`, `code=`, `sig=`, `Expires=`), and every `download_url` | Drop the link; say what it was ("the screenshot's download link") |
| Private hosts | Preview deployments, tunnels, internal hosts, the target host when the target isn't public | `<preview host>` |
| Customer data | Names, phone numbers and records that aren't the run's own prefixed test data | `<customer data>` |

The session's `report_url` stays: it opens only for signed-in members of the session's organization. A public share link (`revyl session share` without `--private`) never goes on the page unless the person asked to make the session public.

## Text

Run every string that reaches the page or the summary through one filter: step descriptions, validation reasoning, status reasons, `timeline.json` action labels, log lines, request rows, the run's notes. Validation reasoning often repeats what was on screen, a signed-in user's email included, and action labels and logs carry full URLs.

```bash
HOST_RE=$(printf '%s' "$PRIVATE_HOST" | sed 's/[.]/\\./g')
redact() {
  sed -E \
    -e 's/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/<email>/g' \
    -e 's#https?://[^ "<>)]*[?&](X-Amz-[A-Za-z]+|Signature|Expires|token|code|sig|key)=[^ "<>)]*#<signed link>#g' \
    -e 's/eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}/<token>/g' \
    -e 's/(^|[^A-Za-z0-9_])(sk|ghp|gho|rvl|pk)_[A-Za-z0-9]{16,}/\1<token>/g' \
    ${HOST_RE:+-e "s/$HOST_RE/<preview host>/g"}
}
```

Set `PRIVATE_HOST` to the target's hostname when it isn't public (and run the filter once per private host). Keep a list of every host the run touched, from its notes and the report's `navigate` steps, and decide for each whether it's public.

## Screenshots and the clip

Open every screenshot and look at it. Box out each email, name, token, URL bar or address showing a private host, and notification text that isn't the run's own data. The box covers the whole value, with a few pixels of margin:

```bash
ffmpeg -loglevel error -y -i "$OUT/media/E1.png" \
  -vf "drawbox=x=12:y=760:w=260:h=28:color=black:t=fill" "$OUT/media/E1.masked.png"
```

Use the same boxes on the clip for the whole of its length when the masked value stays in place (a signed-in sidebar, an address bar); when it moves, cut the clip shorter or pick another moment. Then look at the first, middle and last frames of the masked clip:

```bash
ffmpeg -loglevel error -y -i "$OUT/media/clip.mp4" -vf "drawbox=x=12:y=760:w=260:h=28:color=black:t=fill" \
  -c:v libx264 -crf 30 -preset veryfast -an -movflags +faststart "$OUT/media/clip.masked.mp4"
D=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$OUT/media/clip.masked.mp4")
for t in $(awk -v d="$D" 'BEGIN { print 0, d / 2, d - 0.2 }'); do
  ffmpeg -loglevel error -y -i "$OUT/media/clip.masked.mp4" -ss "$t" -frames:v 1 "$OUT/raw/clip-at-${t%%.*}.png"
done
```

Only `*.masked.*` files go into the page. Screen coordinates in the report are in screenshot pixels, so a box that fits the screenshot fits the full-size video; scale it when the clip is scaled (a 1280-pixel-wide screen in a 960-pixel clip: multiply by 0.75).

## The leak check

Run it on the finished page and summary, and for an artifact on its folder and its preview, which holds the values Revyl captured. Any hit stops the hand-off, and the push, until it's fixed:

```bash
for f in "$OUT/proof.html" "$OUT/summary.md" "$OUT"/artifact/manifest.json "$OUT"/artifact/frames/* "$OUT/artifact/.revyl-artifact-preview.html"; do
  [ -f "$f" ] || continue
  sed -E 's#data:[a-z]+/[a-z0-9.+-]+;base64,[A-Za-z0-9+/=]+#data:…#g' "$f" | grep -n -E \
    -e '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}' \
    -e 'X-Amz-|Signature=|[?&](token|code|sig|Expires)=' \
    -e 'eyJ[A-Za-z0-9_-]{8,}\.' -e '(^|[^A-Za-z0-9_])(sk|ghp|gho|rvl|pk)_[A-Za-z0-9]{16,}' \
    -e 's3\.amazonaws\.com|storage\.googleapis\.com|cloudfront\.net' \
    ${PRIVATE_HOST:+-e "$PRIVATE_HOST"} && echo "LEAK in $f"
done
```

The check reads text only. Screenshots and the clip are cleared by looking at them, every one, after masking.
