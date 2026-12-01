# DockGrove

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/DockGrove-wordmark-dark.png">
  <img alt="DockGrove — Everything within reach." src="app/Assets.xcassets/Brand/DockGrove-wordmark.imageset/DockGrove-wordmark.png" width="420">
</picture>

**Apps, widgets and window controls in a personal Dock for macOS.** Pin an app, restore a minimized window, check Codex usage or open your companion’s playroom from the same bar. DockGrove runs alongside Apple’s Dock until you choose replacement mode.

[Try the interactive Dock](https://dockgrove.com/) · [Setup](SETUP.md) · [Support](https://dockgrove.com/support)

![DockGrove with app shortcuts and widgets](website/web/public/assets/dockgrove-native-bar.png)

DockGrove runs on macOS 14 or later on Apple silicon and Intel Macs. The planned direct license is **$9.99 once** for version 1 and its maintenance updates on three personal Macs. Public purchases and commercial downloads are in preparation. Developers can build the app from source using Xcode. The [release checklist](docs/COMMERCE.md) covers checkout, signing and distribution.

Compatible Macs can enable **Notch quick access** in Settings → Appearance → Notch. The resting notch matches the system camera housing. Hover or click to open a short horizontal strip. Home contains controls and searchable widgets; the second Files tab holds the file tray. Use the page controls to explore without growing the shelf. Appearance settings control the notch width, and Files has separate Tray and AirDrop drop zones. See [notch behavior and validation](docs/NOTCH.md).

Toolbar dimensions are available in Settings → Appearance → Size & Position. Drag a number badge left or right, or use its −/+ buttons, to adjust width, height, and icon size. Compact, Balanced, and Spacious previews apply presets; Fit width to content chooses between a content-sized bar and your chosen width. Changes save automatically and support Undo layout. Widget and display choices expand into searchable inline panels, and on/off settings use switches.

Unavailable pinned apps keep their saved position, including when restoring a layout. A question-mark icon identifies a missing app or disconnected volume; right-click to replace or remove the pin.

## Windows and companions

To use the Dock with a keyboard, choose **Focus DockGrove** in its menu bar menu. Control-F8 (or Fn-Control-F8) reaches the Mac’s status menus. Left and Right or Tab and Shift-Tab select a tile across pages. Option–Left or Option–Right moves the selected pinned app or widget one position. Return or Space opens it. Control-Return opens the selected tile’s shortcut menu. On macOS 15 and later, use your configured contextual menu shortcut if you’ve changed it, or use the Menu key on a supported keyboard. With VoiceOver, press VO-Shift-M on the tile. Escape closes the menu, then Escape again leaves the Dock.

The overlapping-windows button at the side of every Dock page opens **Your windows**, a resizable overview grouped by app. Type to filter, choose a window with Up or Down and press Return to bring it forward. You can also click a card. Escape closes the overview. For a browser tab, open its browser window and select the tab there. Restoring and focusing windows uses Accessibility permission. Mission Control opens macOS’s live window previews. To see windows from one app, right-click its icon and choose **Show All Windows**. That view has the same search, filters and keyboard controls.

If macOS cannot open an app, DockGrove explains how to recover without removing the app or changing your saved layout. Its Window menu also lets you minimize, zoom, and return to DockGrove’s own open controls.

Click your companion to open its **Playroom**. Click a bowl to offer food or water, the ribbon ball to play, the bed to rest, or open floor to explore. The buttons below the room offer the same care actions.

To switch animals from the Dock, right-click the companion and open **Choose companion**. Each of the nine animals has a portrait in the menu. In the playroom, **Details** lets you change species, rename your companion and check its care meters. To rename by keyboard, open Settings, press ⌘K, type “rename my pet” and press Return. Enter the new name and press Return to save. The room supports full screen and preserves an unfinished name edit when reopened.

New docks hide when ordinary app windows overlap them, including floating docks. Move to the nearest screen edge to reveal the Dock. Existing saved visibility choices remain yours to control in Behavior. See the [interaction audit](docs/INTERACTION_AUDIT_2026-11-21.md) for fixes, regression cases, and testing boundaries.

## Repository layout

To set up a local environment or the CI/CD pipeline, start with [SETUP.md](SETUP.md) and [`.env.example`](.env.example).

- [`app/`](app/) contains the native macOS app, assets, build scripts, tests, and Xcode project.
- [`website/`](website/) contains the website, commerce backend, and web tests.
- [`docs/`](docs/) contains shared product and release documentation.

Open `app/DockGrove.xcodeproj` in Xcode. Use the **DockGrove** scheme with the **Development** configuration for local source testing, and **DockGrove Tests** for regression tests. The **Commercial** configuration enforces the direct-license gate and needs the public license configuration described in [commerce setup](docs/COMMERCE.md). Debug/Release and the StoreKit testing scheme retain the earlier purchase experiment; they are not the direct-release build. The checked-in project can be regenerated from `app/project.yml` with `cd app && xcodegen generate`.

## Companion and personalization

Nine distinct SpriteKit pixel-art companions use shared GPU textures and complete-body frames, eased walking and turning, gentle idle blinks, settling and sleeping. The dragon flies. All sixteen poses per animal are checked for transparent margins and consistent scale. Care and focus progress remain local. Drag any app or widget onto another tile to take its position; apps, widgets, clock and usage tiles share one saved order. A colored border marks the drop target. Keep holding over a page arrow for just over half a second to turn the page; keep holding to continue through pages, then move onto a tile and release. Dropping directly on an arrow is a shortcut to move to the adjacent page. Releasing elsewhere outside the tiles cancels the move. Grab the small accent-colored handle at the top of a Dock to move it; replacement docks remain at the bottom while companion docks can float. Themes and arbitrary accent colors are independent for each Dock under Settings.

## Requirements

- macOS 14 Sonoma or newer.
- Apple Silicon or Intel Mac. The build produces a universal app.
- Xcode Command Line Tools to build from source (`xcode-select --install`).
- A compatible Codex CLI signed in with ChatGPT for Codex allowances. API/team usage widgets require their own provider admin keys; other widgets work without these connections.

## Install

### Download a build

The 1.0 candidate is not yet a public commercial release. Development CI artifacts are for review, not paid fulfillment. A configured commercial build will activate with a test license issued by the test backend; its private release artifact is served only through the license-checked download endpoint.

Do not replace an installed working Dock during review. The development build uses a separate bundle identity. Legacy public downloads remain historical artifacts with their original license.

To identify the copy you have open, click the DockGrove menu bar icon and choose **Help → About DockGrove** for its edition, version and build number. **Help → Show Running Copy in Finder** selects the application on disk. **Help → DockGrove Help** opens the setup guide.

Builds are ad-hoc signed for local testing, **not Developer ID signed or notarized by Apple**. If macOS blocks a build you trust, use its **System Settings → Privacy & Security → Open Anyway** flow. Do not disable Gatekeeper globally.

### Build from source

```sh
git clone https://github.com/dylanlasensky/DockGrove.git
cd DockGrove/app
xcodebuild -project DockGrove.xcodeproj -scheme DockGrove -configuration Development -derivedDataPath .build/xcode build
# Open the development build only when ready to review:
open .build/xcode/Build/Products/Development/DockGrove.app
```

The **Development** configuration builds a universal, ad-hoc-signed app with a separate development bundle identifier. The **Commercial** configuration (scheme **DockGrove Commercial**) enforces activation; first run `swift Scripts/ValidateLicenseConfig.swift`, then pass only the public license-server URL, verification public key and key ID as build settings (`DOCKGROVE_LICENSE_SERVER_URL`, `DOCKGROVE_LICENSE_PUBLIC_KEY`, `DOCKGROVE_LICENSE_KEY_ID`) — see [commerce setup](docs/COMMERCE.md). **CommercialQA** builds the locked state under its own bundle identifier. An unconfigured commercial build fails closed. It packages the exact owner-supplied icon into standard macOS icon sizes. Build outputs are excluded from version control. Ad-hoc rebuilds may require you to re-enable macOS privacy permissions; stable distribution requires a consistent Developer ID signature.

## First setup

1. Click **+** on DockGrove. Choose **Add App…** to search installed apps or **Browse Widgets…** to open the Library. In the app picker, **Browse for an app…** accepts an app from a custom folder or connected drive. You can also open Settings from the menu-bar icon or the sliders button.
2. In **Library**, search for a task like “set a timer,” “memory,” or “black cat.” Each widget has a preview and a short description. Choose **Add to Dock**, or switch to **Apps** to pin an application. Select **In my Dock** to see and remove items you already added. For a starting point, open **Quick start guide**. **Choose apps…** lets you pin several apps in one visit. You can also drag apps from Finder onto **+** or **Applications**. Undo removes the group you just added. You can also choose a widget set. It adds only the missing widgets and offers **Undo**.
3. Expand **Arrange items on your Dock** and select a tile. Use **Move earlier**, **Move later**, or **Remove**. You can also drag tiles across the preview and the bar. Use **Undo layout** or **Redo layout** to compare arrangements. In Settings, ⌘Z undoes and ⇧⌘Z redoes. When you’re typing in a field, those shortcuts edit the text.
4. Open **Appearance → Theme & Color** to follow your Mac’s appearance or choose a finish and accent. **Size & Position** controls the bar’s size and placement. **Widgets** controls card style and individual widget shapes. You can also right-click the bar and choose **Dock Appearance…**.
5. In **Behavior**, choose a display, automatic hiding, hide-on-overlap, and window snapping. Enable **Use DockGrove as my Dock** for replacement mode. Your original Apple Dock preferences return when you turn replacement off or quit.
6. Open **Saved layouts** in the sidebar to save or apply a layout. When a name is already in use, choose the layout to update or save a numbered copy. Export saves all your layouts together. Import adds every layout in the backup and keeps your existing layouts. Each backup supports up to 5,000 layouts and 16 MiB. Use **Manage docks…** to manage extra bars.
7. In the direct-license build, choose **Activate DockGrove** on a locked Dock to open **Access** and enter your license key. You can also deactivate this Mac in **Access**. In the StoreKit build, **Purchases** contains the Plus and Full Access offers and Restore Purchases.

In Settings, choose **Find a setting** (⌘K), use the up and down arrows to choose a result, and press Return to open it. Escape takes you back. Type an app’s name or “pin Safari” to reach its **Add to Dock** or **Remove from Dock** button. Try “move widgets” to rearrange the bar, “add a second dock” to manage your Docks, or “rename Siamese” to open the companion name field. Search “minimized windows” to open the window overview. Use the arrow keys to choose a window and press Return to bring it forward. Choose **Set up…** on a pinned account widget to open its connection settings.

The DockGrove menu-bar icon always gives access to Settings, show/hide, usage refresh, Apple Dock restoration, and Quit. **Done** closes Settings. ⌘W closes Settings and ⌘Q quits while DockGrove is active.

## Features

| Feature | Available now |
| --- | --- |
| Native glass Dock | Bottom replacement; top/bottom companion mode; selected display; full-screen/session/sleep suppression; true auto-hide; optional hide-on-overlap; icon sizes, accents, whole-card pages |
| App management | Searchable Add/Replace picker, position-preserving replacement, Undo, pinned/running apps, running indicators, drag reorder and contextual actions |
| App search | Installed-app discovery, filtering and location disambiguation; refresh for installed, moved or removed apps |
| Saved layouts | Save/apply/remove layouts; JSON export and import |
| ChatGPT plan usage | Actual returned Codex allowance buckets, percentages remaining, reset times, manual or five-minute refresh |
| Focus timer | Choose 5, 15, 25, or 50 minutes. Pause, resume, or reset to the selected duration. The timer remembers your session when you reopen DockGrove. |
| Quick note | Editable note saved automatically on this Mac |
| Tasks | Local tasks, completion toggles, individual removal, clear completed |
| File shelf | Add files and folders, drop file shortcuts, drag out, open, reveal, and open Downloads |
| System information | Live CPU sparkline, active/wired/compressed memory use, network throughput, battery/charging state, installed RAM and available disk space |
| Calendar | See the next seven days of Mac calendar events. A connected calendar updates each minute and when events change. |
| Clipboard | Opt-in text history, up to 20 entries in memory, click to copy, clear history |
| Weather | Apple WeatherKit current conditions, feels-like temperature, and manual city search |
| GitHub | Public repositories or existing `gh` sign-in; stars/forks, open issues and PRs, latest Actions run, optional five-minute refresh, stale/error states |
| Bookmarks | Local named HTTP/HTTPS links; add, open, remove |
| Folders & Downloads | Choose a folder, navigate up/into subfolders, search, sort by name or newest, open, reveal, drag files out |
| Stopwatch | Start, pause/resume, laps, reset |
| Drink water | Personal daily goal, count, midnight reset, optional hourly sound while running |
| Habits | Daily completion toggles and up to 366 recorded completion dates per habit |
| Time progress | Day, month and year progress in your local calendar |
| World clocks | Add/remove IANA time zones, including daylight-saving handling |
| Converter | Offline length, mass, temperature, decimal/binary data conversions |
| Screenshot | Interactive region capture to clipboard; macOS screenshot/recording toolbar |
| Color picker | Native screen sampler; copy hex color |
| Quick controls | Mission Control, Emoji & Symbols, Trash, sound/display/network settings shortcuts |
| Apple Reminders | Explicit opt-in connection, read incomplete reminders, mark selected reminders complete |
| Widget organization | Search library, move widgets earlier/later, remove by right-click, space and separator entries |
| Login startup | Native macOS login item registration; approval status shown |
| Music | Opt-in Spotify or Apple Music connection, track/artist, previous/play-pause/next, ten-second polling while connected |

## New in 0.7

- **Multiple docks.** Settings → Manage all docks adds up to three extra docks. Each has its own apps, widgets, paging, display, position and appearance. Removing an extra Dock saves its layout and widget data. Use Restore in the same window to bring it back, even after restarting DockGrove. Only the main dock replaces Apple's Dock. Extra layouts can sit at the top, bottom, or a floating position. Page arrows keep whole widgets reachable. Display choices retain a physical display identifier and fall back safely if disconnected.
- **Window snapping:** Enable it in the main Dock's Settings, grant macOS Accessibility, then hold Option while dragging a title bar. Pause briefly at an edge for the preview and release. Sides create halves, corners create quarters, top maximizes, and the bottom edge uses the bottom half. Escape cancels; Windows → Undo layout restores the original frame. Requiring Option is configurable. Other apps' minimum sizes still apply. This is not native macOS workspace reservation.
- **Appearance:** Glass, Graphite, Pearl and System themes; independent dock widths, horizontal alignment and floating height; arbitrary accents; appearance saved with layout profiles. Reduce Transparency and Reduce Motion are respected.
- **Music:** Spotify artwork and local Apple Music artwork, with an optional subdued background sampled from the album. A neutral fallback keeps transport usable when art is unavailable. Spotify artwork requests go to its image CDN; images are bounded, downsampled and held in memory.
- **Companion cat:** Enable Companion cat, name your cat, feed, play or rest. Completed DockGrove focus sessions grant joy and levels. Needs do not decay for time spent away; no application or keystroke tracking is used.

The website candidate lives in [`website/`](website/), with a separate test-commerce Worker configuration. The [public website](https://dockgrove.com/) presents the candidate with checkout unavailable until configured. Read [website setup](website/README.md) before testing; live sales require separate owner configuration and approval.

## New in 0.6

- Claude Code allowance windows through its supported local status-line interface.
- Gemini CLI session tokens and requests by model, imported locally without retaining prompts or responses.
- A new static website with original DockGrove branding, scroll storytelling, interactive product demos, and reduced-motion support.
- Separate free Cloudflare preview hosting and the historical development download. This is not the commercial purchase artifact.

See [AI connection instructions](docs/AI-CONNECTIONS.md) for setup, privacy, and provider limitations.

## New in 0.5

- **A coherent identity:** an original monochrome DockGrove mark, a redesigned app icon, quiet typography, translucent surfaces, rounded widget cards and consistent spacing. Native SF Symbols remain familiar; DockGrove does not use Apple's logo or imply Apple affiliation.
- **Useful at a glance:** timers, task lists, calendar agendas, music, system graphs, water progress and AI reports now show their actual content directly on the Dock. Focus, stopwatch, water and connected music have inline controls. Compact tiles remain available.
- **Any accent:** choose White or None for a neutral workspace, a curated color, or the macOS color picker for a custom RGB color. Custom colors persist and travel with layout exports.
- **Window resizing:** waits for asynchronous app layout, retries size/position changes, and temporarily restores standard resize behavior for apps with enhanced accessibility UI. The operation runs off the UI thread. Success means the actual frame matched; genuine minimum-size restrictions still produce an explanation and preserve Undo.
- **Calculator:** offline arithmetic with parentheses, powers, percentages and explicit invalid-expression/division-by-zero errors.
- **Currency:** daily reference rates for 15 currencies, swap direction, editable amount and rate date. Refresh sends only the selected currency pair to [Frankfurter](https://frankfurter.dev/); amounts remain local. These are reference rates, not transaction quotes.
- **Voice memos:** explicit microphone permission, record, pause/resume, stop/save, playback inside DockGrove, export and Finder reveal. Audio stays in `~/Library/Application Support/DockGrove/Voice Memos`; quitting stops recording. Nothing is uploaded.
- **Audio** lets you choose headphones or speakers. The output list follows device changes while the controls are open. Use the slider to adjust a supported device’s volume.
- **App groups:** create named collections of pinned apps, launch from a compact grid, and remove groups without touching installed apps.
- **Web search:** query DuckDuckGo, Google or Bing in your browser.

## Connected widgets and Dock behavior

- Whole-tile Dock pages prevent right-edge overflow. Swipe horizontally with two fingers over the Dock to turn one page. Previous/next controls, page count and Settings stay visible, including with all widgets enabled.
- **Windows**: move a selected window to halves, quarters, maximize or center, choose a display, focus, minimize and undo. Allow DockGrove in Privacy & Security → Accessibility, then Refresh windows. Native full-screen windows must leave full screen first. Apps may enforce their own minimum sizes; DockGrove reports constraints and preserves Undo. Option-drag edge snapping is also available; window thumbnails are not implemented.
- **Google Calendar**: add Google in macOS Internet Accounts, enable Calendars, then connect the widget and select calendars belonging to that account. DockGrove reads the next seven days through EventKit; macOS owns Google sign-in and synchronization. The general Calendar widget can include iCloud, Google and other configured calendars. Both refresh while connected and support Disconnect. No custom Google OAuth client is needed.
- **Spotify and Apple Music**: separate widgets can be enabled together. Open the installed player, then Connect / refresh and allow Automation. Track, artist, playback state and transport controls refresh every ten seconds while connected. Reads run off the UI thread with a timeout; an exited player or failed read clears stale track data. The original Music widget remains as a combined panel.
- **OpenAI API, Claude API and Cursor team usage**: enable each from the widget library, enter that provider's organization/team admin API key in its secure field, and press Save & connect. Keys are stored in macOS Keychain. Refresh is explicit, with optional hourly polling for the current session. Disconnect & forget removes the saved key. Reports cover the last seven days; API widgets show tokens and Cursor shows separate activity counts. These require admin access and do not show ChatGPT Plus, Claude Pro/Max or personal Cursor subscription allowances. No API inference is performed.

API references: [OpenAI organization usage](https://developers.openai.com/api/reference/resources/admin/subresources/organization/subresources/usage/methods/completions), [Claude usage reports](https://platform.claude.com/docs/en/manage-claude/usage-cost-api), [Cursor team analytics](https://cursor.com/docs/account/teams/admin-api). Calendar setup: [Apple's calendar account guide](https://support.apple.com/guide/calendar/add-calendars-and-calendar-accounts-icl4308d6701/mac).

## Connect Codex allowance usage

1. Sign in with **ChatGPT** in Codex.
2. In DockGrove Settings, choose **Connect & refresh**.
3. If the executable is not detected, select it with **Choose…**. Common locations include `/opt/homebrew/bin/codex`, `/usr/local/bin/codex`, and the Codex CLI bundled with the ChatGPT desktop app.
4. Enable **Refresh usage automatically** if desired. Clicking the usage tile shows allowance details and reset times.

DockGrove calls the documented local `account/rateLimits/read` app-server method. It does not send prompts, run inference, redeem reset credits, scrape your chats, copy browser cookies, or parse credential files. Codex owns authentication and contacts OpenAI to retrieve your account's limits.

**This is not a general ChatGPT message counter.** It displays the allowance buckets the Codex service exposes for your account. Regular chat message quotas may not be included. API-key-only accounts may not expose subscription usage. Missing data is shown as unavailable; a failed refresh keeps a clearly marked previous reading.

Protocol reference: [OpenAI Codex App Server](https://developers.openai.com/codex/app-server/).

## GitHub widget

Enable **GitHub** in the widget library. Enter `owner/repository` or a GitHub repository URL, then press **Refresh GitHub**. Public access uses GitHub’s public REST API and needs no sign-in. For private repositories, install GitHub CLI, sign in yourself using `gh auth login`, and select **Use existing GitHub CLI sign-in**. DockGrove only runs `gh api --hostname github.com --method GET`; it does not request tokens or edit repositories. CLI errors are shown without printing potentially sensitive stderr.

Latest build status distinguishes queued/running/completed states. A failed refresh keeps a visibly marked previous reading. Switching repositories or access modes clears the previous repository and ignores responses from old requests. Actions or issues that are unavailable do not erase otherwise available repository metadata. This widget supports github.com, not GitHub Enterprise hosts yet.

## Permissions and data

- **Microphone:** requested only from Record new memo. Recordings remain local until you explicitly export them.
- **Currency:** sends only a currency pair to Frankfurter when refreshed.
- **Web search:** sends the typed query to the chosen search engine when you press Search.
- **Reminders:** requested only from Connect / refresh Reminders. Completing a reminder writes that selected change to Apple Reminders.
- **Screen capture / color:** invoked only by their buttons; macOS handles any required permission. Screenshot capture goes to the clipboard; the toolbar can choose a save location.
- **GitHub:** sends the repository name to GitHub when refreshed. Optional CLI mode uses the account already signed in to `gh`. No DockGrove credential store.
- **Window management:** opt-in Accessibility access permits reading window titles and moving/resizing selected windows. Titles remain in memory.
- **AI API widgets:** explicitly saved admin keys reside in Keychain and are sent only to the provider API. Reports stay in memory. Credentials are never exported with profiles.
- **Calendar:** requested only when you press Connect / refresh calendar. Events are read into memory; DockGrove does not edit them.
- **Music:** macOS asks for Automation permission for your chosen player. Open Spotify or Music and play a track before connecting. Disconnect stops polling.
- **Clipboard:** disabled on every launch until explicitly enabled. Text history stays in memory and clears when you quit. Copies marked concealed, transient, or automatically generated are skipped. Apps do not all mark sensitive text, so disable capture when copying sensitive information.
- **Weather:** city search uses Apple geocoding, then WeatherKit’s native Swift API for current conditions. Requests happen only when you refresh; the device’s location is not requested. Apple Weather attribution and data-source links appear with the results. Live access requires WeatherKit-enabled signing; see [WeatherKit setup](docs/WEATHERKIT.md).
- **Notes, tasks, shelf paths, layouts, preferences:** stored locally in DockGrove's macOS preferences. Layout exports contain app paths and appearance settings, not notes, tasks, credentials, or clipboard history.
- **File shelf:** stores shortcuts to originals. Removing a shelf item does not delete the file. The shelf follows a tracked file or folder when Finder moves or renames it. Reconnect the drive if the item is unavailable. If another file takes its name, or an editor saves a new copy that macOS cannot identify as the same document, choose **Locate…** to select the file you intend to keep. To update an existing shortcut in place, right-click it and choose **Choose another item…**. Undo restores removed shortcuts and their order, including after clearing the notch tray.
- **Telemetry:** no DockGrove analytics or tracking server.

## Apple Dock restoration

Replacement mode journals the original `autohide` and `autohide-delay` preferences before making changes, including whether each key was absent. It sets auto-hide and a long reveal delay so Apple’s Dock does not compete with DockGrove at the bottom edge. It does not patch macOS or remove Dock icons. A brief desktop flash occurs when the native Dock restarts.

Quitting or choosing Restore Apple Dock restores the exact journaled values. Relaunch recovers an interrupted session before reapplying the saved replacement choice. If DockGrove crashes, preferences remain changed until recovery; the menu-bar Restore action and this command are available:

```sh
/path/to/DockGrove.app/Contents/MacOS/DockGrove --restore-dock
```

Quit a running DockGrove before using command-line recovery. If necessary, change auto-hide directly in System Settings → Desktop & Dock. Restoration failures retain the journal for retry. A second normal DockGrove instance cannot take ownership of the first instance’s Dock settings.

DockGrove excludes native full-screen Spaces and suppresses its panel when the active regular app covers the selected display, during session inactivity, and while displays sleep. Hidden means no visible panel and no interception of clicks. A quarter-second edge dwell reveals an auto-hidden Dock; it hides 0.7 seconds after leaving. Full-screen suppression takes precedence over popovers. Background utilities’ transparent overlays are excluded from full-screen detection. Window-bounds detection is conservative; unusual games/video players and more display configurations still need hardware validation.

## Tests

Run these commands from `app/`:

```sh
xcodebuild test -project DockGrove.xcodeproj -scheme "DockGrove Tests" -configuration Development -derivedDataPath .build/xcode
```

All testing runs through Xcode (⌘U on the **DockGrove Tests** scheme, or `xcodebuild test`). The `DockGroveTests` XCTest bundle runs inside the app and collects code coverage. Native view and window-state checks are a UI test: run the **DockGrove Native Tests** scheme on a logged-in desktop. Live GitHub, Codex, currency, system, audio and Apple Weather checks are skipped unless you opt in with `TEST_RUNNER_DOCKGROVE_LIVE_TESTS=1 xcodebuild test …` (optionally `TEST_RUNNER_DOCKGROVE_WEATHER_CITY`). Live service checks are explicitly separate from offline regression tests.

The Swift `CodexFixture` tool runs locally without credentials or network calls. It checks the actual subprocess handshake, notification handling, and split response framing. Decoder tests cover multiple usage buckets, legacy fallback, missing windows, percentage bounds, and persistence formats for layouts and tasks. Regression tests also cover Dock visibility timing, negative display coordinates, durable preference restoration and failure retries, local utility persistence, stopwatch timing, folder search, bookmark validation, unit conversions, and GitHub response states. GitHub Actions runs two independent universal builds and offline test jobs on pushes and pull requests. See [validation details](docs/VALIDATION.md).

## Current limitations and roadmap

The current version has these limits:

- Up to four independent docks, each selecting a display. Left/right vertical layout and automatic profile switching are not implemented.
- Weather refreshes when you request it and uses the first matching city. Include a state or country for names shared by several places. Temperatures follow your Mac’s regional settings.
- Tasks and Focus sessions are saved on this Mac. A running Focus timer keeps its deadline while DockGrove is closed. If it finishes while you’re away, your companion receives the session credit when you return. Stopwatch laps last until you quit. Apple Reminders is a separate opt-in widget.
- The System chart keeps CPU history for the current session while pinned, including on other Dock pages. Compact and shaped System tiles show the battery. Opening details starts CPU, memory and network readings. Closing the last details panel stops those readings when no chart is pinned. Hardware temperature and peripheral battery telemetry are not implemented.
- No native minimized-window tiles, arbitrary third-party notification badges, Handoff, or system-wide workspace reservation. Public-API window controls and document drops improve everyday use but do not provide full native Dock parity.
- No automatic update service, Apple notarization, or App Store distribution yet. Login startup needs an installed app and may require macOS approval.
- Codex allowances, supported Claude Code allowance windows, Gemini CLI session tokens, GitHub, OpenAI/Claude API usage, and Cursor team analytics are supported. Gemini consumer-chat quotas, ordinary ChatGPT message counts, and mail integrations remain unimplemented. Commerce is a local/test candidate and has not been validated with live provider credentials. API metrics and session tokens do not represent consumer-plan limits.
- Screenshots, unit/currency conversion, color picking, voice memos and app groups are supported. Wallpaper services, per-app audio mixing and window thumbnails remain unimplemented.
- Music and calendar need end-to-end validation across OS versions and real permission states. Multi-display placement needs testing on more hardware.

See [CoolDock comparison](docs/COOLDOCK-COMPARISON.md) for the sourced gap audit. Next priorities are window previews, additional supported providers, and multi-display hardware coverage. Production readiness requires broader testing and a signed/notarized release process.

## Project structure

```text
app/Sources/App.swift        App lifecycle, windows, placement, auto-hide, menu
app/Sources/DockBehavior.swift Visibility policy and transactional Apple Dock recovery
app/Sources/Utilities.swift   Local utility models and native system integrations
app/Sources/UtilityViews.swift Local utility popovers
app/Sources/GitHubWidget.swift Read-only GitHub REST and CLI client
app/Sources/GitHubView.swift  GitHub connection and activity UI
app/Sources/BehaviorTests.swift Regression checks
app/Sources/NativeTests.swift Opt-in native rendering/window checks
app/Sources/Model.swift      Apps, layouts and settings
app/Sources/Usage.swift      Read-only Codex usage client and data models
app/Sources/Views.swift      Main Dock, app tiles, usage details, settings
app/Sources/Toolkit.swift    Widget state, persistence, timers, integrations
app/Sources/ToolViews.swift  Widget popovers and library settings
app/Sources/SelfTests.swift  Decoding and persistence-format checks
app/DockGroveTests/          XCTest suites (offline regressions, opt-in live checks)
app/DockGroveUITests/        Native rendering and window-state UI test
app/CodexFixture/            Offline app-server protocol fixture tool
app/SignInFixture/           Deterministic sign-in fixture tool
app/DockTestHost/            Full-screen AppKit test host
app/Scripts/MakeIcon.swift   Exact-logo macOS icon packaging
app/project.yml              XcodeGen source for the project, configurations and schemes
```

## Contributing

Issues and pull requests are welcome. For bugs, include macOS version, processor type, app version, reproduction steps, and expected behavior. Do not attach credentials, private calendar data, or clipboard contents. Keep optional permissions and integrations opt-in, and include checks appropriate to changed behavior.

## License and proposed commercial transition

The existing [MIT license](LICENSE) and required notices are preserved. Legacy copies retain their permissions. The 1.0 paid offer does not itself retroactively close the source or revoke MIT rights. Proposed commercial terms and the file/release boundary require owner approval before live sales; see [the transition document](docs/COMMERCIAL-LICENSE-TRANSITION.md). Apple, Spotify, OpenAI, and other product names belong to their respective owners.

Connection setup lives in **Settings → Connections**. Widget settings shortcuts open the relevant music, calendar, reminders, or usage integration. Provider apps and Internet Accounts handle sign-in; access switches and key setup remain in DockGrove Settings.
