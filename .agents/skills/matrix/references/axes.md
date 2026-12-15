# Matrix axes

Every cell sets its axes on `revyl device start`, so the app opens already in that state. Use only values the CLI lists; anything else is refused, and a refusal can still bill a session.

| Axis | Values | How a cell sets it |
| --- | --- | --- |
| Device and OS | Exact pairs from `revyl device targets --platform <ios\|android> --json`: each entry's `Model` and `Runtime` | `--device-model "<Model>" --os-version "<Runtime>"` |
| Appearance | light, dark | `--appearance dark` |
| Text size | iOS `ax-xl` (the first code at or above 200% for body text) or `ax-xxxl`; Android `2.0` (exactly 200%, the largest) | `--font-size ax-xl` / `--font-size 2.0` |
| Orientation | portrait, landscape | `--orientation landscape` |
| Accessibility | Increase contrast (iOS and Android); bold text, reduce motion and display size (Android only) | `--increase-contrast`, `--bold-text`, `--reduce-motion`, `--display-size largest` |
| Locale | Only when asked | `--locale fr_FR` |

## Per platform

- **iOS simulators** refuse bold text, reduce motion and display size; don't plan those cells on iOS. Text size takes a content size code (`xs` to `xxxl`, `ax-m` to `ax-xxxl`; `l` is the default). No code is exactly 200%: `ax-l` puts body text at about 194% and `ax-xl` at about 235%.
- **Android emulators** take a text scale from 0.5 to 2.0 (1.0 is the default). Bold text needs Android 12 (API 31) or later. Display size takes Android's own steps: `small`, `default`, `large`, `largest`; which exist depends on the screen.
- **Cloud browsers and Macs** have none of these settings, so they aren't matrix targets.

## The two matrix checks

Run both on the baseline, and the one that fits on each other cell, as the cell's last validation:

- Layout (text size, landscape, display size): "No text on screen is cut off, overlapping or unreadable, and every button is fully visible."
- Readability (dark, contrast): "Every label, price and icon on screen is readable against its background."
