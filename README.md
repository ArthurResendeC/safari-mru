# Safari MRU Tab Switcher

**Ctrl+Tab in Safari in most-recently-used (MRU) order, with a thumbnail overlay**, like Firefox, Zen Browser, Chrome extensions or Windows Alt+Tab.

Safari's built-in Ctrl+Tab cycles through tabs left to right. This project makes it switch to the tab you used last, the way most other browsers can.

Hold **Ctrl** and press **Tab** to move forward through the list, **Shift+Tab** to move back, and release Ctrl to switch tabs. **Esc** closes the overlay without switching, and clicking a card switches to that tab. A quick tap (Ctrl+Tab and release) toggles straight between your two most recent tabs, without showing the overlay.

The app also turns **⌘T** into an Arc-style command bar: it searches open tabs in every window and your Safari history, searches the web through [unduck](https://unduck.link) (DuckDuckGo `!bangs`, resolved locally), opens URLs and supports prefix shortcuts. See [⌘T command bar](#t-command-bar).

**⌘⇧C** copies the current tab's URL to the clipboard, like Zen Browser. If there is no URL to copy (no window, empty tab), the Mac beeps. This replaces Safari's own ⌘⇧C (Web Inspector's element selection) while the app is running.

Personal project, not on the App Store: you build and run it on your own Mac.

## How it works

Two pieces work together:

| Piece | What it does |
| --- | --- |
| **Extension** (Safari Web Extension, MV3, TypeScript) | The only piece that can see the tabs. Keeps the usage order per window, takes the thumbnails and sends everything to the app. |
| **Menu bar app** (Swift) | Intercepts the keyboard, draws the native overlay and switches tabs. |

```
Safari ──(tab events)──▶ extension ──(fetch 127.0.0.1:47823)──▶ app
                                                                 │
keyboard ──(CGEventTap: Ctrl+Tab)──────────────────────────────▶ app ──(AppleScript)──▶ Safari switches tab
```

- **Keyboard:** a `CGEventTap` in the app swallows Ctrl+Tab, Ctrl+Shift+Tab and Esc **only while Safari is frontmost**, and detects when Ctrl is released. Because it runs before Safari sees the keys, it works everywhere: Start Page, address bar, PDFs and iframes.
- **Extension → app:** the extension's background script calls `fetch` on a minimal HTTP server in the app, which only listens on `127.0.0.1`. On every change it sends the tab list (title, URL and position) and the thumbnails. Thumbnails are taken with `tabs.captureVisibleTab` when a tab is activated or finishes loading, and scaled down to 320px.
- **App → Safari:** switching is done through AppleScript, by tab position, checking the URL. It doesn't depend on the extension process being alive.
- **Fullscreen video:** the content script reports when the page enters fullscreen (Fullscreen API). If the current tab is fullscreen when switching, the app sends Esc to Safari, waits for the extension to confirm that fullscreen ended (up to 1.5s) and only then switches tabs, like Zen does. Esc is only sent when fullscreen has been confirmed.
- **Overlay:** a SwiftUI `NSPanel` that doesn't steal focus from Safari, with a blurred background, centered on the screen of the Safari window.

### Without the app (fallback)

If the app isn't running, or hasn't received data from the extension yet, Ctrl+Tab goes through to the page. The extension's **content script** then takes over and shows an HTML overlay inside the page, in a closed Shadow DOM. This mode requires [remapping Safari's native shortcuts](#3-remap-safaris-native-shortcuts) and has more limitations (see below).

## ⌘T command bar

While the app is running and has data from the extension, **⌘T** in Safari opens a bar at the top of the window instead of a new tab.

| What you type | What shows up |
| --- | --- |
| nothing | the 5 most recently used tabs in the window, and **New tab** |
| text | tabs from **every window** with those words in the title or URL, pages from your **Safari history**, a web search through unduck and Google suggestions |
| something like `apple.com` or `localhost:3000` | **Open** the URL in a new tab |
| `gh react` | search in the `gh` mode (see below) |

- **↑/↓** or **⌃N/⌃P** move the selection, **Enter** runs it, **Esc** closes the bar, and clicking a row runs that row.
- Picking a tab from another window brings that window to the front.
- **⌘T again** while the bar is open opens Safari's native new tab, with focus in the address bar.
- Without the app, or before the extension has sent data, ⌘T works as usual.

**History:** Safari doesn't let extensions read the history, so the app reads `~/Library/Safari/History.db` directly. It opens the file read-only and copies nothing. This needs **Full Disk Access**: System Settings → Privacy & Security → Full Disk Access → **+** → `build/Build/Products/Debug/SafariMRU.app`. The app's menu shows whether access is granted and has a shortcut to that setting. Without the permission, ⌘T just doesn't show history. Typing a site's name, such as `railway`, puts its home page first. Search result pages and pages already open in a tab are left out.

Suggestions send what you type to Google, like any browser address bar. They aren't requested for URLs, `!bangs` or inside a mode.

Web searches go to `https://unduck.link?q=…`. Bangs like `!gh react` or `!yt lofi` jump straight to that site; text without a bang goes to unduck's default (Google, unless you change it on unduck.link).

### Prefix modes

Modes live in `~/Library/Application Support/SafariMRU/commands.json`. The app creates this file the first time, and the menu item **Edit ⌘T commands…** also opens it:

```json
{
  "modes": {
    "gh": { "label": "GitHub", "url": "https://github.com/search?type=repositories&q=%s" },
    "yt": { "label": "YouTube", "url": "https://www.youtube.com/results?search_query=%s" }
  }
}
```

- `%s` is replaced by the URL-encoded query.
- Typing `gh foo` and pressing Enter opens it directly.
- Typing just `gh` and pressing Enter **locks the mode**: a badge with the mode's name appears, and everything you type after that goes to it. Backspace on an empty field leaves the mode.
- The file is reread on every ⌘T, so you don't need to restart the app.

## Requirements

- macOS with a recent version of Safari.
- **Full Xcode** (the Command Line Tools are not enough), selected with `xcode-select`:
  ```bash
  sudo xcode-select -s /Applications/Xcode.app
  ```
- Node.js 22.18+ or 23.6+ (the build script is TypeScript run directly by Node).
- An Apple ID added to Xcode (Settings → Accounts). A free account is enough. See [Code signing](#code-signing).

## Installation

```bash
git clone https://github.com/ArthurResendeC/safari-mru-tab-switcher.git
cd safari-mru-tab-switcher
npm install
echo YOUR_TEAM_ID > .team-id   # see "Code signing"
npm run dev:safari
```

`dev:safari` builds the JavaScript, compiles with `xcodebuild` and opens **SafariMRU.app**. It lives in the menu bar (stacked rectangles icon), with no window and no Dock icon.

### 1. Enable the extension

1. Safari → Settings → Advanced → check **Show features for web developers**.
2. Without a Team ID signature: **Develop → Allow Unsigned Extensions**.
3. Safari → Settings → Extensions → turn on **SafariMRU** and choose **Allow on Every Website**. Without this permission there are no thumbnails.

### 2. Grant the app's permissions

- **Accessibility**, for the event tap: the app asks when it opens. Turn on SafariMRU in System Settings → Privacy & Security → Accessibility. The app notices within 2 seconds.
- **Automation**, to control Safari: accept the "SafariMRU wants to control Safari" prompt. If Safari was closed when the app opened, the prompt shows up on the first Ctrl+Tab.

The menu bar icon's menu shows the state of each permission and how many tabs and thumbnails the app has received from the extension. If it says "no data yet", switch tabs once in Safari. You can also turn on **Open at login** from that menu.

Permissions are tied to the app's signature. With a developer certificate they survive rebuilds. With ad-hoc signing, macOS may ask again after each build.

### 3. Remap Safari's native shortcuts

Recommended, because it keeps the [fallback mode](#without-the-app-fallback) working. While the app is running and has data, it already intercepts Ctrl+Tab before Safari.

1. System Settings → Keyboard → Keyboard Shortcuts → **App Shortcuts** → **+** → application **Safari**.
2. Add **both** items, named **exactly** as they appear in Safari's **Window** menu (in your system language):

   | Menu item | Native shortcut | Suggested new shortcut |
   | --- | --- | --- |
   | Show Next Tab | ⌃⇥ | ⌃⌥⌘] |
   | Show Previous Tab | ⌃⇧⇥ | ⌃⌥⌘[ |

   In Portuguese, the items are *Mostrar Próxima Aba* and *Mostrar Aba Anterior*. Don't use shortcuts with Tab: they usually don't work for menu items.
3. Quit Safari with **Cmd+Q** and open it again.
4. Check the Window menu: the new shortcuts must appear next to both items. If it still shows ⌃⇥, the name didn't match.

## Code signing

Safari only loads unsigned extensions with **Allow Unsigned Extensions** turned on, and that option is turned off **every time Safari restarts**. To avoid depending on it, sign with a developer certificate:

1. Xcode → Settings → Accounts → **+** → Apple ID. A free account creates a "Personal Team".
2. Find your Team ID:
   ```bash
   defaults read com.apple.dt.Xcode IDEProvisioningTeamByIdentifier | grep teamID
   ```
3. Save it to `.team-id` (already in `.gitignore`) or export `SAFARI_MRU_TEAM`.
4. Run `npm run dev:safari`. Xcode creates the "Apple Development" certificate automatically.

The certificate is valid for one year. After that, just rebuild. The project doesn't use any capability that needs a provisioning profile, so the free account's 7-day expiration doesn't apply.

If Xcode complains that the bundle id is already used by another team, replace `br.com.arthurresende.SafariMRU` with your own in `xcode/SafariMRU/SafariMRU.xcodeproj/project.xcproj` and in `xcode/SafariMRU/SafariMRU/AppDelegate.swift`.

## Development

| Command | What it does |
| --- | --- |
| `npm run dev:safari` | JS build + `xcodebuild` + reopens the app. Run it after every change. |
| `npm run dev` | esbuild in watch mode + `tsc --noEmit --watch`. |
| `npm run build` | Only generates `extension/dist/`. |
| `npm run typecheck` | TypeScript type check. |

Safari has no hot reload and no "load unpacked extension": every change needs a new `npm run dev:safari`. After it, reload the page.

**Debugging:**
- Content script: the page's own Web Inspector (Cmd+Option+I).
- Extension background: Develop menu → Web Extension Background Content → SafariMRU.
- App: `log stream --predicate 'subsystem == "SafariMRU"'`.
- State the app has received from the extension: `curl http://127.0.0.1:47823/debug`.

### Project structure

```
extension/
  manifest.json         # MV3; copied to dist/
  build.ts              # esbuild → dist/background.js, dist/content.js
  src/
    background.ts       # usage order, thumbnails, tab switching
    native.ts           # sends state and thumbnails to the app
    content.ts          # fallback: keyboard + in-page overlay
    overlay.css         # inlined into content.js
    types.ts            # messages + browser/chrome shim
xcode/SafariMRU/
  SafariMRU/            # menu bar app (not sandboxed)
    main.swift          # agent entry point (LSUIElement)
    AppDelegate.swift   # menu, permissions, open at login
    KeyboardTap.swift   # CGEventTap: Ctrl+Tab, ⌘T, Esc, Ctrl release
    Switcher.swift      # session logic (same semantics as content.ts) + TabActivator
    Overlay.swift       # NSPanel + SwiftUI
    CommandBar.swift    # ⌘T bar: panel, rows, suggestions, keyboard
    CommandParse.swift  # pure ⌘T logic: prefixes, URL detection, tab ranking
    CommandConfig.swift # commands.json (prefix modes)
    SafariHistory.swift # reads Safari's History.db (SQLite, read-only)
    StateServer.swift   # HTTP on 127.0.0.1:47823 (/state, /thumb, /ping, /debug)
    TabStore.swift      # tab state + in-memory thumbnails
    SafariBridge.swift  # AppleScript to switch tabs and open URLs
  SafariMRU Extension/  # appex that bundles the extension (sandboxed)
dev-safari.sh           # build + signing + open the app
```

The Xcode project **references** the files in `extension/dist/` one by one (`manifest.json`, `background.js`, `content.js`) instead of copying them. That's why the CSS is inlined into `content.js`. If you need a new file in `dist/`, it has to be added to the Xcode project.

## Known limitations

**Thumbnails**
- Safari only allows capturing the visible tab, so each tab only gets a thumbnail after it has been visited.
- **They start empty every time Safari opens.** Tabs get new IDs, and thumbnails are only kept in the app's memory. Saving them to disk is out of scope.
- They are a snapshot taken on activation or when loading finishes. Later changes to the page don't update the thumbnail.
- Without a thumbnail, the card shows the site's initial.

**Order**
- It's per window: tabs from other windows don't show up.
- It's lost when Safari closes, for the same reason as the IDs. The list starts over from the visual order.

**Sync:** after the app opens, it only receives data when some tab changes. Until then, Ctrl+Tab falls back to the mode without the app.

**In the mode without the app**, the shortcut doesn't work on the Start Page, in empty tabs, on Safari's internal pages, in PDFs, on `file://`, with focus in the address bar or inside an iframe. The overlay also only covers the page area, not the whole window.

## Roadmap

- [ ] Search in the overlay: type while holding Ctrl.
- [ ] Global list option, mixing tabs from all windows.
- [ ] Settings: delay before showing the overlay, thumbnail size.

## Ready-made alternatives

TabBack / TabBack Lite, on the App Store, solves the same problem if you don't want to build anything.

## License

[MIT](LICENSE)
