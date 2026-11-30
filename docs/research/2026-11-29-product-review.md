# DockGrove product review

November 29, 2026

## Design decisions

| Reference | What we took from it | Where it appears in DockGrove |
| --- | --- | --- |
| [Apple’s macOS product page](https://www.apple.com/os/macos/) | Give each capability an identifiable place and show it in use. | The opening Dock is interactive. The three feature close-ups show apps, widgets, and usage individually. |
| [Apple’s onboarding guidance](https://developer.apple.com/design/human-interface-guidelines/onboarding) | Teach a task in context and defer optional setup until it matters. | Quick Start leads to the Library or Behavior settings. It explains when the Windows cube needs Accessibility. Locked sections take the user directly to activation. |
| [Raycast](https://www.raycast.com/) | Put a usable next action and Mac compatibility where visitors can find them. | The hero opens the Dock customizer. The release panel gives compatibility, planned price, device limit, and a working link to release updates. |
| [DockMate’s window controls](https://www.macenhance.com/dockmate.html) | Demonstrate the result of selecting a particular window. | The Windows cube demo can restore a minimized sample, shows the result, and returns keyboard focus when dismissed. Support distinguishes app windows from individual browser tabs. |
| [Apple’s energy efficiency guide](https://developer.apple.com/library/archive/documentation/Performance/Conceptual/power_efficiency_guidelines_osx/Timers.html) | Tie recurring work to its useful lifetime and wait for completion events where available. | A paused stopwatch stops scheduling redraws. Removing the Claude usage model releases its polling timers. The music helper waits for process termination after its output closes. |
| [W3C guidance on interaction and animation](https://www.w3.org/WAI/WCAG22/Understanding/animation-from-interactions.html) | Let people navigate and use features with motion reduced. | The homepage has a reduced-motion browser check. The launcher and Windows demo also have keyboard checks. |

## What the measurements cover

- The production system-monitor sampling code accumulated 128 Mach host references over 64 samples on the starting revision. The same measurement on the revised sampler accumulated zero. This measures a specific leak. Battery life and long-session CPU use require separate measurements.
- The live homepage contained 846 elements and 55,280 bytes of HTML. The revised production export contains 703 elements and 46,225 bytes. Decorative feature close-ups now render just the content visible in each card.
- Chromium accessibility checks covered the home, support, purchase and recovery pages at 390 and 1280 pixels, plus the open window picker in dark mode at both widths. The mobile menu reached all four links by keyboard. Escape returned focus to the control that opened it. The minimum measured contrast across the hero caption improved from 4.49:1 to 6.44:1. These checks sample real screens and interactions.
- For release verification, the website workflow compares the deployed homepage, purchase page and recovery page with the exported pages, then checks the referenced scripts and styles. A missing deployment credential fails the publication step. Local exports and browser tests establish candidate behavior.

The public site currently describes a planned commercial release. Signing and notarization, availability of the paid download, and a successful live payment and recovery are separate release milestones.

## Finding and changing Dock items

In a fresh 960 × 690 Settings window on the starting revision, the layout preview pushed every widget card below the fold. Choosing apps and widgets in Quick Start dismissed the guide without opening a chooser. The Dock’s plus opened only the application picker. A person looking for a timer had to know its name was Focus. Clock and Codex usage were missing from the widget gallery entirely.

We used the following references to guide the redesign. The checks below use local macOS and browser fixtures. They are task walkthroughs and automated interactions, not a study with first-time participants.

| Reference | Decision |
| --- | --- |
| [Apple’s Mac widget gallery](https://support.apple.com/guide/mac-help/mchl52be5da5/mac) | Give each item an explicit Add or Remove action and keep search, categories, and drag placement available together. |
| [Apple on onboarding](https://developer.apple.com/design/human-interface-guidelines/onboarding) | Offer optional starter sets that show their contents before adding them. Add only missing widgets and preserve the user’s existing Dock. |
| [Apple on search fields](https://developer.apple.com/design/human-interface-guidelines/search-fields) and [Raycast’s searchable library](https://manual.raycast.com/quicklinks) | Let someone search for the task they have in mind. Use a separate filter when they want to inspect their current Dock. |
| [Apple on segmented controls](https://developer.apple.com/design/human-interface-guidelines/segmented-controls) | Group appearance controls by what they change. Size and position share a pane, and the primary Dock has its own notch pane. |
| [Apple on Undo and Redo](https://developer.apple.com/design/human-interface-guidelines/undo-and-redo) | Make it safe to try a layout. Edits from the app picker, widget gallery, and Dock participate in one chronological history. |

At the same minimum size, the revised window shows three starter choices and three complete, actionable widget cards. In a fresh full-access development profile, Study is marked Added, Focus and Clock offer Remove from Dock, and Companion offers Add to Dock. The cards hold their positions during edits. The existing mixed-undo failure was reproduced on the starting revision by adding one pin in the app picker and another in Settings. Undo removed both. The regression test verifies that the user can undo those edits individually. Additional tasks cover selecting and moving a tile across page boundaries without dragging, adding a partially present starter set, undoing a profile switch, and importing an older layout.


## Searching by task

Apple’s [System Settings search](https://support.apple.com/guide/mac-help/mchl8d10839d/mac) lets a person describe what they want to change before choosing a result. DockGrove’s Settings search opens the corresponding pane or control. We checked “dock width” against Size & Position, “snap windows” against Window snapping, and “pomodoro” against the widget library. Back preserves the user’s current library search.

The launcher walkthrough used a disposable app directory. The original scanner and search found “vscode” but missed “VS Code,” and the chooser offered no way to select an application outside its normal folders. The revised picker matches both queries, lets people browse for an app, and gives feedback when a selection is already pinned. Quick Start opens the Apps gallery so several apps can be pinned in the same visit. The Dock’s plus remains a quick route to add a single app. We compared the search behavior with [Apple’s Spotlight app launcher](https://support.apple.com/guide/mac-help/open-apps-in-spotlight-mh35840/mac) and [Raycast’s application search](https://manual.raycast.com/applications).

For account-based widgets, adding a tile and authorizing a service are separate user actions. Pinned cards now open their own setup controls. The account actions follow [Apple’s guidance on requesting permission in context](https://developer.apple.com/design/human-interface-guidelines/privacy).

On the website, the accent swatches now update the preview. Native radio controls support the arrow keys, and phones have 44-pixel targets. WebKit checks cover switching palettes and retaining the chosen color when changing themes. Automated Chromium accessibility scans found zero violations on the home, support and accessibility pages at 390 pixels in light mode and 1280 pixels in dark mode. These checks cover those pages and states. [Apple’s touch guidance](https://developer.apple.com/design/tips/) and [W3C radio group interaction](https://www.w3.org/WAI/ARIA/apg/patterns/radio/).


## Keyboard access, layout recovery and the companion room

Apple documents Control-F8 for focusing status menus and Control-F3 for focusing the system Dock. DockGrove offers **Focus DockGrove** in its own menu. People can select a Dock, reach tiles across page boundaries and return to their previous app. The app chooser leaves text editing shortcuts with the search field and supports immediate presentation with Reduce Motion. [Mac keyboard shortcuts](https://support.apple.com/en-us/102650)

The saved-layout review reproduced two indistinguishable rows after saving the same name. Reusing a name now offers a numbered copy or an explicit update. Existing duplicates show an ordinal, theme, accent and app count. Browsing color collections previews the available swatches while clicking a swatch applies it. A remembered custom hue is available again after reopening Settings. [Apple color wells](https://developer.apple.com/design/human-interface-guidelines/color-wells) · [Undo and redo](https://developer.apple.com/design/human-interface-guidelines/undo-and-redo)

Opening the same app picker repeatedly triggered repeated walks through application directories. DockGrove now reuses a scan for 15 seconds. Refresh Applications bypasses that interval, and opening the picker after it expires reconciles added and removed apps in the background. [Apple energy efficiency guidance](https://developer.apple.com/library/archive/documentation/Performance/Conceptual/power_efficiency_guidelines_osx/DiscretionaryTasks.html)

For the companion room, the same four care actions are available on the illustrated furnishings and as named controls. A person can click a bowl or reach it through keyboard navigation. A text response accompanies each care action. Reduce Motion lets a companion reach its station without animated travel. [Designing for games](https://developer.apple.com/design/human-interface-guidelines/designing-for-games/) · [Apple motion guidance](https://developer.apple.com/design/human-interface-guidelines/motion)

The animation review checked the sixteen source poses of all nine animals. Inconsistent padding shifted the dragon sideways between wingbeats and displaced the fox’s feet between walking rows. Registration now centers the whole drawings while preserving intentional lift. The three cat sheets include a dedicated paw-wash drawing, full walk cycle, blink and curled sleep. Animal-specific measurements and the room controls are covered by disposable native fixtures. These checks measure this implementation and supplement visual review.

## Everyday use on November 30

A clean installation exposed two keyboard problems. Choosing **Browse widgets** from Quick Start could leave the Apps search active. In **Your windows**, Return could restore the first document even after the user moved to another result. Native tests type into the destination field, move through fifteen windows, switch filters and restore the highlighted document. Modified arrows still edit text, including during input-method composition. [Apple’s Spotlight keyboard interaction](https://support.apple.com/guide/mac-help/mchlp1008/mac)

Finder tests moved a file and created an unrelated document with its former name. The shelf follows the selected original across the rename. Sharing resolves the reference when the receiving service requests it. Multi-file drops preserve the order received from Finder and open the selection together. The tests use disposable documents and exercise the Mac’s file and sharing APIs. [Apple’s file system guide](https://developer.apple.com/library/archive/documentation/FileManagement/Conceptual/FileSystemProgrammingGuide/AccessingFilesandDirectories/AccessingFilesandDirectories.html) · [Opening multiple documents in one app](https://developer.apple.com/documentation/appkit/nsworkspace/open(_:withapplicationat:configuration:completionhandler:)) · [Transferable proxy representations](https://developer.apple.com/documentation/coretransferable/proxyrepresentation)

Focus now remembers a running deadline or paused duration across a relaunch. Reset returns to the chosen preset, and a session completed during an absence gives the companion one credit on return. Weather uses the Mac’s regional temperature preference for both the current reading and “feels like.” Tests cover U.S., British and explicit Celsius settings without a live weather request. [Apple’s timer controls](https://support.apple.com/guide/clock-mac/set-timers-apdw3d5aebf9/mac) · [Foundation measurement formatting](https://developer.apple.com/documentation/foundation/measurement/formatstyle/usage)
