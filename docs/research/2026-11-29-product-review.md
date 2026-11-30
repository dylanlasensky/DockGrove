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
