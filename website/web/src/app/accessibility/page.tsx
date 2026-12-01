import Link from "next/link";
import type { Metadata } from "next";
import { sharedOpenGraph } from "@/lib/metadata";
import Brand from "@/components/site/Brand";
import PreviewBanner from "@/components/site/PreviewBanner";
import SkipLink from "@/components/site/SkipLink";

export const metadata: Metadata = {
  title: "Accessibility",
  description:
    "What DockGrove and its website support for VoiceOver, keyboard use, Reduce Motion, Increase Contrast, text size and Dark Mode, and the known gaps.",
  alternates: { canonical: "/accessibility" },
  openGraph: {
    ...sharedOpenGraph,
    title: "Accessibility — DockGrove",
    description:
      "What DockGrove and its website support today, the known gaps, and how to report a problem.",
    url: "/accessibility",
  },
};

/** Every claim here is backed by app/Sources or website/web/src. Keep it that way when either changes. */
export default function AccessibilityPage() {
  return (
    <>
      <SkipLink />
      <PreviewBanner />
      <main className="section document" id="main" tabIndex={-1}>
        <Brand />
        <h1>Accessibility</h1>
        <p>
          What the DockGrove 1.0 release candidate and this website support today, and where they
          fall short. Updated November 30, 2026.
        </p>
        <p>
          Automated tests read accessibility labels, operate keyboard controls, and check Reduce Motion
          for companions. A full VoiceOver walkthrough and an independent accessibility review remain
          open release tasks.
        </p>

        <h2>VoiceOver</h2>
        <p>
          DockGrove is built with native SwiftUI and AppKit controls, which carry standard
          accessibility behavior. Custom controls have their own labels in the main places you would
          expect:
        </p>
        <ul className="my-4 list-disc space-y-2 pl-5 text-[var(--muted)]">
          <li>App tiles speak the app’s name and say when an app is unavailable.</li>
          <li>Dock page buttons and the settings button are named.</li>
          <li>
            The companion tile reports its name and mood. In the Playroom, open Details to read
            Fullness, Energy and Joy. Each meter has a name and a percentage that updates as you care for your companion.
          </li>
          <li>Dock size controls in Settings report their current value.</li>
          <li>
            The file tray and AirDrop area offer named actions, such as removing a file or clearing a
            selection, so they do not depend on dragging.
          </li>
          <li>Decorative artwork is hidden from VoiceOver.</li>
        </ul>

        <h2>Keyboard</h2>
        <ul className="my-4 list-disc space-y-2 pl-5 text-[var(--muted)]">
          <li>
            Press Control-F8 (or Fn-Control-F8) to reach the Mac’s status menus. Use the arrow keys to
            reach DockGrove and choose <strong>Focus DockGrove</strong>. If you use more than one Dock,
            choose its name. Left and Right or Tab and Shift-Tab move between tiles, including across pages.
            Option–Left or Option–Right moves the selected pinned app or widget one position.
            Return or Space opens the selection. Control-Return opens an app or widget’s shortcut menu.
            On macOS 15 and later, use your chosen contextual menu shortcut if you’ve changed it, or
            use the Menu key on a supported keyboard. With VoiceOver, press VO-Shift-M on the tile.
            Escape closes the menu. Press Escape again to leave the Dock. An auto-hidden Dock stays
            visible while you navigate.
          </li>
          <li>
            <strong>⌥⌘D</strong> turns hiding on or off for your primary Dock from anywhere, the same shortcut as
            Apple’s Dock. It needs no Accessibility permission.
          </li>
          <li>
            The menu bar menu lists shortcuts for Settings (⌘,), hiding (⌥⌘D), showing or hiding
            DockGrove (⌘D) and refreshing usage (⌘R). Only ⌥⌘D is registered system-wide.
          </li>
          <li>
            The Applications launcher has a search field. Arrow keys move the selection, Return opens
            the result, and Esc closes the launcher.
          </li>
          <li>
            In the Applications stack, type the first few letters of an app’s name to select it.
            Use the arrow keys to move, Return to open the app, or Esc to close the stack.
          </li>
          <li>
            Esc closes Settings and the app windows panel. It also closes the open notch when that
            option is on, and cancels a window snap in progress.
          </li>
          <li>Text fields in widgets, such as tasks and the calculator, submit with Return.</li>
        </ul>
        <p>
          In the Library, press <strong>⌘F</strong>, type a widget name or task and choose <strong>Add to Dock</strong>.
          Select <strong>In my Dock</strong> to find its <strong>Remove from Dock</strong> button.
          In <strong>Arrange items on your Dock</strong>, select a tile and choose <strong>Move earlier</strong> or <strong>Move later</strong>.
          In Settings, <strong>⌘K</strong> opens <strong>Find a setting</strong>. Use the up and down arrows while typing
          to choose a result. Return opens it and Escape goes back.
          Search “rename my pet” to open the name field in the companion’s Playroom. Press Return to save the name.
          The Windows widget also offers
          buttons to place a selected window on a screen edge.
        </p>

        <h2>Reduce Motion</h2>
        <p>
          With Reduce Motion on in macOS, app tiles stop lifting and scaling on hover, and animated
          changes in Settings and the notch are removed. The app chooser and Applications stack
          appear and dismiss immediately. Moving Dock items or selecting a search result skips the
          animated transition. Companions stop walking and hold a still
          pose, and their drawing drops to one frame per second.
        </p>

        <h2>Contrast and transparency</h2>
        <p>
          With Increase Contrast on, the outline of the Dock becomes much stronger. Standard macOS
          controls follow the setting on their own. With Reduce Transparency on, the Dock uses a
          solid system background and widget surfaces become more solid.
        </p>

        <h2>Text size</h2>
        <p>
          The app does not offer a text size setting, and most of its custom text uses fixed sizes.
          Settings can make icons larger, from 32 to 64 points, and make the Dock taller, but this
          does not enlarge the text.
        </p>

        <h2>Dark Mode</h2>
        <p>
          The Automatic theme follows your macOS appearance. Pearl always stays light. Glass and
          Graphite always stay dark. The notch is always dark.
        </p>

        <h2>This website</h2>
        <p>
          The first keyboard link on each public page is <strong>Skip to content</strong>. Press Return
          to move focus to the main content. Links and controls show a visible focus ring. Reduced-motion settings turn off
          CSS animations and transitions. Document pages like this one follow your system’s light or
          dark setting, respond to increased-contrast and reduced-transparency settings, and size
          their text so it follows your browser’s font setting. Page zoom is not blocked on any page.
        </p>

        <h2>Known gaps</h2>
        <ul className="my-4 list-disc space-y-2 pl-5 text-[var(--muted)]">
          <li>
            <strong>VoiceOver.</strong> Some icon-only buttons rely on a tooltip instead of an
            explicit label. App tiles expose their running state to assistive technology.
          </li>
          <li>
            <strong>Window snapping.</strong> Snapping to screen edges needs a pointer drag. Use the
            Windows widget instead.
          </li>
          <li>
            <strong>Contrast.</strong> Increase Contrast strengthens the Dock outline and the window
            overview symbol. Widget cards retain their usual styling. Contrast over Glass varies with your
            wallpaper and has not been measured, and accent colors are your choice, so some may be
            harder to read.
          </li>
          <li>
            <strong>Text size.</strong> The app has no Dynamic Type or equivalent scaling, so its
            text will not grow with a system text size preference.
          </li>
          <li>
            <strong>Not evaluated.</strong> Voice Control and use without color cues have not been
            evaluated.
          </li>
          <li>
            <strong>Website.</strong> The home page has a fixed design. It does not follow your
            system’s dark setting, much of its text uses pixel sizes that ignore browser font
            settings, and it does not have a separate high-contrast theme. The website tests check
            keyboard focus and scan the public pages for accessibility issues in light and dark appearances.
          </li>
        </ul>

        <h2>Report a problem</h2>
        <p>
          If something in DockGrove or on this site stops you from doing what you came to do, tell us
          through <Link href="/support">support</Link>. Say what you were trying to do, your macOS
          version, and any assistive technology you use. Do not post email addresses, license keys
          or payment information publicly.
        </p>
        <p className="support-link">
          <Link href="/">← Back to DockGrove</Link> · <Link href="/support">Support</Link> ·{" "}
          <Link href="/privacy">Privacy</Link> · <Link href="/terms">Terms</Link>
        </p>
      </main>
    </>
  );
}
