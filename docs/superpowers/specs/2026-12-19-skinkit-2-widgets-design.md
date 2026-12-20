# SkinKit 2.0 Widgets

**Proposed design · 19 December 2026 · Provenance pause menu first**

A player can pause a game on a translucent aqua monitor and find the same silver chassis and clear keys surrounding the pause controls. They can switch to a walnut TV without losing their place, changing a game setting or relearning the controls.

Ship one pause menu with interchangeable visual parts. Swift and JSON describe the same parts. SwiftUI owns interaction. “Widgets” here means in-app controls. The existing PVWidgets home screen package is independent.

## 1. Player experience

In **Appearance → Interface Style**, preview a focused action, a pressed key, a disabled key, a toggle and a long translated label over a sample bezel. Apply commits the choice. Cancel restores the previous appearance. Keep Color Theme, Interface Style, Bezel and Controller Skin independently editable. Show a small “Using …” line with the winning source.

- **Fixed** uses the chosen style even with a different bezel. Keep existing users on their current appearance until they opt in.
- **Match Bezel** reads a recommendation from the active bezel. A disabled, missing or unrecognized bezel falls back to Fixed. A bezel change never writes a new preference.
- **Match System** uses the app’s system mapping, then Fixed. An explicit per-system style override wins over either automatic mode. Fixed always wins over automation.
- **Preset** previews a coordinated combination and lists the settings it will change. Offer “Keep my colors”. A manual palette always wins over a suggested palette. Never silently replace a controller mapping or skin.
- Keep the in-game override scoped to the paused session’s view tree. Library and settings retain their own appearance. If an installed style goes missing, preserve its ID, show the built-in fallback and offer to retry.

Resolve preferences in PVUI from a single snapshot of settings, system, active bezel and available styles. Deliver an immutable environment value to that scene. Two windows may resolve differently. Never mutate a process-wide picker theme to style a game.

## 2. Art direction

Use material detail around content. Keep labels, values and focus marks on predictable, legible surfaces. Preserve color families for related actions when contrast permits. Every preset must work with an unrelated palette and with effects disabled.

| Style | Bezel and housing | Widget signature | Focus |
|---|---|---|---|
| Afterglow / RetroWave | Dark smoked surround, magenta trim | Cyan edges, grouped icon colors, angled primary key | Pink outline and inset |
| Walnut 76 | Rounded tube, walnut veneer, satin brass | Ivory save keys, charcoal rockers | Amber lamp and key border |
| Workbench | Warm molded case, louvers | Beveled keys and cobalt title strip | Orange key with dark outline |
| Studio RGB | Graphite monitor, calibration bars | Monospaced values, low-glare switches | Inverted strip with pointer |
| Atomic Violet | Purple handheld shell, speaker holes | Candy-colored raised icon discs | Yellow ring |
| Aqua GT | Brushed silver, sharply cut fascia | Blue gel keys and asymmetric corners | Navy keyline |
| **Bubble 2000** | **Clear rounded acrylic over a silver inner tub** | **Domed translucent keys, frosted rails and visible ribs** | **Dark ink ring with a white inner rim** |

Studio RGB’s list from the exploration is a separate layout experiment. Selecting any visual style keeps the same grid, traversal and reading order.

### Bubble 2000 • paired bezel and interface

Capture the 2000–04 translucent desktop and handheld look. The shell should reveal how the object fits together. Avoid blurring the game through every surface.

1. **Bezel.** Start with a deep, rounded clear lip. Layer tinted returns over a pearl-silver tub. Let molded ribs, recessed screws and a short speaker grille show through at the edges. Finish with a smoked inner gasket around the image. Keep the entire game aperture unobstructed in portrait, landscape and every seat. Draw highlights on the housing only.
2. **Widgets.** Reuse the shell tint on shallow trays. Use a pearl floor beneath dark ink, one curved highlight on each bubble key and a darker contact shadow. A pressed dome sinks 1 pt within its bounds. A selected switch moves its thumb and shows On. Reserve the strongest tint for Resume.
3. **Colorways.** Start with Lagoon (aqua), then Frost (clear/silver), Grape and Tangerine. Lagoon reference colors are shell `#53CED7`, silver `#D5DFE5`, ink `#102D42`, focus `#003C63`, primary `#006072` and white primary text. Resolve text against the actual composited fill.
4. **Accessibility.** Reduce Transparency replaces layered resin with opaque tinted plastic. Increased contrast removes glare behind labels. Reduce Motion removes travel. Keep the rim, silhouette, switch position and ink legible in every variant.
5. **Pairing.** Reserve bezel ID `org.provenance.bubble2000.monitor`, style ID `org.provenance.bubble2000` and palette ID `org.provenance.lagoon`. Start with an app-side mapping keyed by stable bezel ID. Later add optional recommendation metadata to the bezel catalog. Ignore unknown IDs. No name matching or sampling pixels from bezel art.

## 3. Implementation boundaries

Reviewed against Provenance `4c56e2fcd3` and the workspace’s SkinKit `0.17.1` pin at `943d6d0c574865f3fca1e467918ae2e10412e4c8`. All new APIs below are proposals.

| Owner | Responsibility |
|---|---|
| SkinKit2Core | Existing shape, paint and material vocabulary. Keep the controller document and standard parts compatible. |
| Proposed SkinKitWidgetCore | Foundation-only document, typed builders, validation, normalization, schema fixtures and state resolver. Depend on SkinKit2Core. |
| Proposed SkinKitWidgets | SwiftUI environment, styles and cached decoration. Depend on WidgetCore and SkinKit2Render. No PV imports. |
| SkinKitBezels | Own the aperture, housing, seat and artwork. Share visual constants through data. Keep SwiftUI out of the bezel model. |
| PVThemes | Supply existing semantic colors via an adapter. Preserve editable palettes and stored selections. |
| PVUI | Map app roles, choose styles, bind actions, own layout, navigation, localization and accessibility. |

SkinKit’s `Skin2StdParts` already parameterizes controller artwork. Its controls carry emulator input semantics. Share paint and drawing primitives while keeping app widgets free of controller hit testing. The pinned `Skin2Material` is Decodable. Give the widget format its own small Codable value types and explicit conversion, avoiding retroactive Codable conformance or a fork of the renderer. Initially support gloss, brushedMetal, plasticGrain and crt where implemented. A renderer must offer a flat fill fallback for every material.

## 4. One model, two authoring paths

```text
Swift result builder ───┐
                        ├─ WidgetStyleDocument → validate → normalize → immutable recipe
JSON decoder ───────────┘             ↕                                      ↓
                                JSON encoder                   role + state + palette + traits
                                                                              ↓
                                                              SwiftUI decoration and native label
```

The builder runs in trusted compiled code and returns values. Ship its exported JSON as a test fixture. An imported file contains only those values. No Swift expressions, callbacks, bindings, selectors, action names, remote resources or view hierarchy cross the boundary.

### Same Lagoon action key in Swift

```swift
let lagoon = try WidgetStyleDocument(
    format: .widgets1,
    id: "org.provenance.bubble2000",
    name: "Bubble 2000",
    base: .standard1
) {
    Widget(.actionTile) {
        Face(.roundedRect(radius: 16))
        Fill(.token(.surface))
        Ink(.token(.text))
        Material(.gloss, intensity: 0.35)
        When(.selected) { Fill(.token(.selection)) }
        When(.pressed) { OffsetY(1) }
        When(.focused) { Ring(.token(.focus), width: 3) }
    }
}
```

### Same document in JSON

```json
{
  "format": "skinkit.widgets/1",
  "id": "org.provenance.bubble2000",
  "name": "Bubble 2000",
  "base": "standard/1",
  "widgets": {
    "actionTile": {
      "face": { "shape": "roundedRect", "radius": 16 },
      "fill": "$surface",
      "ink": "$text",
      "material": { "name": "gloss", "intensity": 0.35 },
      "states": {
        "selected": { "fill": "$selection" },
        "pressed": { "offsetY": 1 },
        "focused": { "ring": { "color": "$focus", "width": 3 } }
      }
    }
  }
}
```

This minimal fixture inherits every other role. The production preset adds explicit panel, primary key and switch recipes. Keep the format version independent of SkinKit’s 2.0 controller schema. Use a separate `.skwidgets.json` sidecar so existing skin readers never need to decode it.

### Contract and precedence

- The document is an Equatable, Sendable, Codable value. Require all five top-level keys in the example. Use reverse-DNS ASCII IDs up to 128 bytes, a display name of 1–64 characters and one built-in base. No recursive inheritance. Reject duplicate keys before dictionary decoding. The builder reports duplicate assignments too.
- Phase one roles are `panel`, `actionTile`, `primaryButton`, `secondaryButton`, `destructiveButton`, `tab` and `badge`. Later introduce toggle, slider, valueRow, radio, checkbox, search, textField and urlField through a versioned extension. Labels, glyphs and values come from the host.
- A recipe contains optional face, fill, ink, material, ring, offsetY and state patches. Patches cannot contain states. Faces start with roundedRect, rectangle and capsule. Radius is 0–32 pt for roundedRect only. Ring width is 1–4 pt, offsetY is 0–2 pt, intensity is 0–1. Require finite numbers. Render inset within host geometry. Use capsule only where content fits.
- Color operands are literal sRGB hex or named tokens. V1 tokens are surface, text, selection, accent, focus, primary, onPrimary, destructive and muted, each prefixed with a dollar sign. Map missing palette entries through the built-in accessible palette. Reject unknown token names. The style cannot suppress a destructive label or replace its meaning.
- Normalize the standard role with the authored role, merging patches by state and replacing each supplied property atomically. Missing properties inherit. Reject null. Apply **selected → pressed → focused → disabled** per property. Disabled suppresses press travel. Host focus and accessibility overrides run last, including a mandatory visible focus indicator for any focusable item. Validate contrast after composition. Use opaque backing and system colors when needed.
- Both encoders and readers use the same field names and defaults. Export the authored document with sorted keys and no resolved colors. Compare normalized values, independent of whitespace or numeric spelling. Keep the base version immutable. A new base receives a new ID.
- Bound v1 input to 64 KiB and depth 12. Reject unknown versions, roles, fields, invalid material names and malformed values with a path and readable explanation. Validate before installation. Keep the last good selection on failure. Bundle only trusted styles in the first release. Future imports cannot shadow built-in IDs.

**Golden case.** Decode the JSON and build the Swift example. Both must resolve selected + pressed + focused to selection fill, text ink, gloss 0.35, 1 pt travel and a 3 pt focus ring. With Reduce Motion, travel becomes zero. Switching palettes changes colors without re-decoding. Export and decode again with no loss.

## 5. Provenance integration

Start with a single action tile in an internal preview. Keep the existing button, command and label. A proposed call site looks like this.

```swift
Button(action: performAction) {
    PauseTileContent(label: tile.label, icon: tile.icon, badge: tile.badge)
}
.buttonStyle(.skinKit(.actionTile, isFocused: isFocused))
```

Install the resolved theme at the pause root. Pass the existing focus signal to the style, read pressed state from ButtonStyle.Configuration and enabled state from the environment. Keep selected separate from focused. Disable hit testing and accessibility on decorative layers. The native control announces its label, value, hint, selected trait and disabled state once.

### First vertical slice

1. **Capture the baseline.** Use the same game, content, screen size and focus for all comparisons. Record a long Core tab → short Game tab transition at top, middle and bottom. Reproduce the reported blank page independently of skin changes.
2. **Separate content and drawing.** In `PVUI/Sources/PVUIBase/PVEmulatorVC/PauseTileFace.swift`, keep PauseTileLayout, its height calculation, scaled type and the label/icon/badge content. Move only fill, stroke, focus treatment and optional icon backing behind the style. Preserve the original rendering when disabled. Avoid a second background from RetroPauseChrome.
3. **Use the current tile button.** In `PauseTileMenuView.swift`, retain action routing, context menus and focus IDs. Use the existing view model as the sole action source. No duplicate gestures. Apply the style to Reset, verify pressed and disabled states, then expand to the grid, panel, tabs, quick actions and footer. Leave the shared RetroPauseChrome defaults intact for library and alerts.
4. **Own scrolling in the host.** The existing routeStack and focusedTileID observers can request different anchors. Instrument both before attributing the bug. Give each tab a stable item anchor and a bottom-pinned flag. On transition, cancel stale scroll requests, wait for the destination’s laid-out IDs and issue one request. An explicit controller focus target wins. Otherwise preserve bottom-to-bottom when leaving the end of a long tab, then prefer a surviving saved destination anchor, then the first enabled item. Short pages align to top. Clamp offsets and reveal the whole focused item. Empty groups show a real empty state. Keep tab semantics separate from submenu entry, which starts at the top.
5. **Keep the same view identities.** Apply a style through the environment. Never key the root by style ID. Preserve tab, query, scroll anchor, focus, sheet, draft selection and text insertion point. A palette or style change cannot resume the game or write a core option.
6. **Respect the uncovered rectangle.** Subtract controller occlusion and safe areas once. Fit header, tabs, actions, focus ring and popovers inside the visible region. Collapse decorative trim first, then reflow columns. Keep a scrollable content area and reachable Resume. Recompute after rotation, keyboard and attachment changes. For a future Catalyst host use the iPad landscape sidebar even in tall windows. Catalyst is outside the current shipping target matrix.

### Input and option editing

Tap or controller confirm activates. Long press or a discoverable secondary controller action opens choices without also executing the primary action. Offer the same command via an accessible menu. Single choice commits one canonical value. Multiselect edits a draft with Apply and Cancel only when the host supports a set. Back dismisses the editor first and restores the invoking tile. Shoulder navigation changes tabs. Controller repeats stop at the last reachable item. Never forward pause inputs into gameplay.

Keep `CoreOptionsListModel` and `CoreOptionsScope` authoritative for option identity and game versus core scope. Preserve raw libretro keys and values independently of localized labels. Compare declared default, persisted override and effective running value. Mark pending restart separately. Removing a game override reveals the core override. Resetting a core option uses its declared default. Label both operations explicitly. An unknown value stays visible with a warning until the user chooses a replacement. Never persist a guessed first choice.

The bundled mGBA header at `Cores/mGBA/Sources/libmGBA-embed/mgba/src/platform/libretro/libretro_core_options.h` is the reference fixture. Verify 13 rows, BIOS enabled, intro skipping disabled, low-pass filtering off with 60% retained, frameskip zero and runtime palette population. Test with stale saved overrides and duplicate display titles. Compare the core declaration, thin-wrapper conversion, stored value, boot replay and displayed selection before classifying a questionable default as a UI bug.

PVCoreBridge already has CoreOption.string. Verify actual wrapper support before enabling free-form edits. Require explicit metadata for URL schemes, length limits, empty values and multiple selection. A string or a list of possible values alone conveys none of those capabilities. Use native fields, validate on commit, permit cancel and never fetch a typed URL automatically. Widget styling does not extend the libretro ABI.

## 6. Delivery and release gates

| Order | Reviewable change | Required evidence |
|---|---|---|
| 1 · SkinKit | WidgetCore model, builder, schema, resolver and Lagoon fixture | Swift/JSON parity, round trips, state matrix, invalid inputs and fallback tests |
| 2 · SkinKit | SwiftUI adapter, one key, panel and material cache. Separately add the Bubble monitor to the bezel catalog | Native previews, seat and aperture snapshots, source and binary product consumption, accessibility variants |
| 3 · Provenance | Pin a verified SkinKit release, add opt-in pause environment and one tile | Original appearance unchanged when off. Verify Reset dispatch once and no focus loss. |
| 4 · Provenance | Separate scrolling regression fix, then complete pause surfaces and Fixed / Match Bezel preview | Pass navigation matrix below. Demonstrate Afterglow, Workbench and Bubble 2000 including paired monitor. |
| 5 · Provenance | Complete Walnut, Studio RGB, Atomic Violet and Aqua GT. Add Match System and preset preview. | Same controls and state across all seven, alternate palettes, invalid-style recovery and opt-out |
| 6 · Follow-up | Option editors, then library, then creator imports and sibling app adoption | Separate bridge review, real-core tests, library performance and untrusted-document validation |

In SkinKit, account for the source and binary distribution paths in Package.swift. Verify the published artifact from a clean consumer before updating PVUI’s exact pin and workspace lockfile. Keep UI adapters out of lower-tier PV packages. Each implementation change targets develop with its own tests and CI. This document authorizes no packaging, app changes or release.

### Acceptance matrix

- **Navigation.** Switch long → short → long ten times while scrolling and while holding a direction. Repeat after filtering removes the anchor. Zero blank pages, double actions or invisible focus. Verify touch, keyboard, physical controller and tvOS remote. Exercise switch, picker, cancel, back and resume.
- **Fit.** Small and large iPhones in both orientations, portrait clamshell with measured coverage, iPad split and landscape, tvOS at viewing distance. Include largest Dynamic Type, long German labels, right-to-left layout, VoiceOver, Reduce Transparency, Reduce Motion and Increase Contrast. Minimum 44 pt iOS targets. Aim for 4.5:1 body text contrast and 3:1 focus boundaries.
- **Visual fidelity.** Capture the exact same focused tile, disabled Quick Load, active tab, modal and running game aperture for every style. Test Lagoon with its matching monitor and with an unrelated bezel. Housing detail must never cover a glyph or alter the gameplay viewport. Reject a style if the selected state and focus become indistinguishable.
- **Performance.** Profile cold open, repeated pause, held-navigation scrolling and style swaps against the current menu on the oldest supported test device. Proposed gate is under one display interval of added p95 pause-open latency and no sustained scroll hitch regression. Cache only static decorations by recipe, size, scale, palette and accessibility traits. Start with an 8 MiB per-scene limit, purge on memory pressure, and check for growth over 50 swaps. No per-frame material rendering while idle.
- **Rollback.** A local feature switch restores the current pause rendering without deleting saved colors, style IDs, bezel selections, game saves or option values. Exercise missing assets, an unsupported document and rapid bezel changes before expanding rollout.

**First shippable milestone:** an opt-in pause menu with three contrasting styles, a paired Bubble monitor, working controller navigation and a one-step return to the original appearance. Keep creator imports and the broader app rollout independent of that milestone.
