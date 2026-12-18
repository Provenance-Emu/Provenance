# MacDesktopKit

Mac desktop behavior shared by Provenance, iCube, iFly and the Drobo Mac apps.

| Target | Imports | Use from |
| --- | --- | --- |
| `MacDesktopRules` | Foundation | Any app, including native AppKit apps |
| `MacDesktopAppKitBridge` | Foundation (AppKit found at run time) | UIKit apps on the Mac |
| `MacDesktopKit` | UIKit | UIKit apps (Mac Catalyst or "Designed for iPad") |

## What it does

- **Menu-bar item** with Open, the app's own rows, Keep Running in Menu Bar, Hide Dock Icon When
  Closed, and Quit.
- **First close asks.** When the last window closes the first time, an alert offers
  *Keep in Menu Bar* or *Quit*, with a checkbox *Hide the Dock icon while no window is open*
  (on by default). The answer is remembered and closing no longer asks.
- **Dock icon.** With no window open and "hide" chosen, the app switches to the accessory
  activation policy: no Dock icon and no ⌘-Tab entry. Any window brings the icon back.
- **Quit when it can't stay.** If the menu-bar item could not be made, the app quits on close.
  If the app says it is busy (a game is running), it quits instead of asking.
- **Change it later** from the menu-bar item, from `closeBehaviorMenu(identifier:)` in the app
  menu (which also has *Ask Again Next Time*), or from Settings through `UserDefaults`.
- **Open Recent.** `OpenRecentMenu.make` builds a File ▸ Open Recent submenu whose entries are
  read each time it opens.

Remembering the answer, the Dock checkbox defaulting to on, and quitting while a game runs are
proposed defaults.

## UIKit app

```swift
var config = MacDesktop.Configuration(appName: "Provenance", statusSymbolName: "gamecontroller.fill",
                                      defaultsKeyPrefix: "provenance.mac")
config.isBusy = { AppState.shared.isEmulating }
MacDesktop.start(config)   // nil on iPhone and iPad
```

Add `MacDesktop.shared?.closeBehaviorMenu(identifier:)` to the app menu in `buildMenu(with:)`.

Apps that already shipped a keep-running switch pass its key as `legacyKeepRunningKey`. A user
who already set that switch is treated as having answered, is not asked, and keeps the Dock icon.

## Native AppKit app (Drobo apps)

Use only `MacDesktopRules`; AppKit is available directly.

```swift
let store = CloseBehaviorStore(keyPrefix: "drivemanager.mac")
var settings = store.load()

func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool {
    switch CloseBehavior.afterLastWindowClosed(settings: settings, hasMenuBarItem: statusItem != nil, isBusy: false) {
    case .quit: return true
    case .stayInMenuBar: applyDockPolicy(); return false
    case .ask:
        DispatchQueue.main.async { askOnFirstClose() }   // NSAlert with suppressionButton as the Dock checkbox
        return false
    }
}

func applyDockPolicy() {
    let hasWindow = NSApp.windows.contains { $0.isVisible && $0.canBecomeMain }
    let policy = CloseBehavior.dockIconPolicy(hasWindow: hasWindow, settings: settings)
    NSApp.setActivationPolicy(policy == .hidden ? .accessory : .regular)
}
```

After the alert, `settings = CloseBehavior.settings(settings, answering: …)` and `store.save(settings)`.

## Window tabs

Not built. See the PR description for the assessment.
