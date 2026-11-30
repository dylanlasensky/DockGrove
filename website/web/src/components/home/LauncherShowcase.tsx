"use client";

import {useMemo, useState, type CSSProperties} from "react";
import Image from "next/image";
import Reveal from "./Reveal";
import s from "./Showcase.module.scss";

type App = {name: string; icon?: string; glyph?: string; tint?: string};

const APPS: App[] = [
  {name: "Finder", icon: "finder"}, {name: "Safari", icon: "safari"}, {name: "Notes", icon: "notes"}, {name: "Calendar", icon: "calendar"},
  {name: "Mail", glyph: "✉", tint: "#3d8bf7"}, {name: "Music", glyph: "♫", tint: "#f5435d"}, {name: "Photos", glyph: "✿", tint: "#f2a33a"}, {name: "Maps", glyph: "➤", tint: "#38b26a"},
  {name: "Messages", icon: "messages"}, {name: "Terminal", glyph: "›_", tint: "#2b2f36"}, {name: "Preview", glyph: "◩", tint: "#5a8de0"}, {name: "Xcode", glyph: "⚒", tint: "#1f6fe0"},
];
const PINNED = ["Finder", "Safari", "Notes", "Calendar"];

type Mode = "launch" | "add" | "replace";
const NOTES: Record<Mode, string> = {launch: "Choose an app to open in the preview.", add: "Choose an app to pin. A check marks apps already in the preview Dock.", replace: "Choose a new app for the second slot in the preview Dock."};
const TITLES: Record<Exclude<Mode, "replace">, string> = {launch: "Applications", add: "Add an app to the Dock"};

const MENUS = [
  {anchor: "safari", items: ["✓Start Page", "DockGrove — Release notes", "-", ">Options", "Show All Windows", "Hide", "Quit", "-", "Replace app…", "Remove from Dock"], hover: "Options", sub: ["✓Keep in Dock", "Show in Finder"], caption: "Right-click an app: windows, Options, Hide and Quit."},
  {anchor: "safari", items: ["✓Start Page", "DockGrove — Release notes", "-", ">Options", "Show All Windows", "Hide", "Force Quit", "-", "Replace app…", "Remove from Dock"], hover: "Force Quit", sub: [], caption: "Hold Option and Quit becomes Force Quit."},
  {anchor: "", items: ["Turn Hiding On", ">Position on Screen", "-", "Restore Apple Dock…", "Dock Settings…"], hover: "Position on Screen", sub: ["✓Bottom", "Top", "Floating"], caption: "Right-click the Dock: hiding, position, Apple’s Dock and settings."},
];

export default function LauncherShowcase() {
  const [mode, setMode] = useState<Mode>("launch");
  const [menuIndex, setMenuIndex] = useState(0);
  const [query, setQuery] = useState("");
  const [pinned, setPinned] = useState(PINNED);
  const [notice, setNotice] = useState("");
  const replacement = pinned[1];
  const results = useMemo(() => {
    const q = query.trim().toLowerCase();
    return q ? APPS.filter(a => a.name.toLowerCase().includes(q)) : APPS;
  }, [query]);
  const menu = MENUS[menuIndex];
  function chooseApp(app: App) {
    if (mode === "launch") {
      setNotice(`${app.name} opened in this preview.`);
    } else if (pinned.includes(app.name)) {
      setNotice(`${app.name} is already in the preview Dock.`);
    } else if (mode === "add") {
      setPinned([...pinned, app.name]);
      setNotice(`${app.name} added to the preview Dock.`);
    } else {
      setPinned(pinned.map(name => name === replacement ? app.name : name));
      setNotice(`${app.name} replaced ${replacement} in the preview Dock.`);
    }
  }

  return <section id="launcher" className={s.launcherSection}>
    <Reveal className={s.sectionHeading}>
      <h2>Find an app. Give it a spot.</h2>
      <p>Search the launcher to open an app, add a favorite, or replace a pinned app.</p>
    </Reveal>

    <div className={s.launcherGrid}>
      <Reveal>
        <div className={s.launcher} role="group" aria-label="App launcher preview with sample apps">
          <div className={s.launcherTop}>
            <p key={mode} className={`${s.launcherTitle} ${s.titleSwap}`}>{mode === "replace" ? `Replace ${replacement}` : TITLES[mode]}</p>
            <div className={s.segmented} role="group" aria-label="Launcher modes">
              {(["launch", "add", "replace"] as Mode[]).map(m => <button key={m} type="button" aria-pressed={mode === m} className={mode === m ? s.segActive : ""} onClick={() => { setQuery(""); setNotice(""); setMode(m); }}>{m === "launch" ? "Open" : m === "add" ? "+ Add" : "Replace"}</button>)}
            </div>
          </div>
          <form className={s.search} role="search" onSubmit={event => { event.preventDefault(); if (results[0]) chooseApp(results[0]); }}>
            <span aria-hidden="true">⌕</span>
            <input type="search" value={query} onChange={e => setQuery(e.target.value)} placeholder="Search" aria-label="Search applications"/>
            <span className={s.searchMore} aria-hidden="true">•••</span>
          </form>
          <div className={s.appsPanel}>
          <ul className={s.appGrid}>
            {results.map((app, i) => {
              const inDock = mode !== "launch" && pinned.includes(app.name);
              return <li key={app.name} style={{"--i": i} as CSSProperties} className={inDock ? s.inDock : ""}>
                <button type="button" onClick={() => chooseApp(app)} aria-label={inDock ? `${app.name}, already pinned` : `${mode === "launch" ? "Open" : mode === "add" ? "Pin" : `Replace ${replacement} with`} ${app.name}`}>
                <span className={s.appIcon}>
                  {app.icon ? <Image src={`/assets/apps/${app.icon}.png`} alt="" width={56} height={56} unoptimized/> : <span className={s.glyph} style={{background: app.tint}} aria-hidden="true">{app.glyph}</span>}
                  {inDock && <span className={s.check} aria-hidden="true">✓</span>}
                </span>
                <span className={s.appName}>{app.name}</span>
                </button>
              </li>;
            })}
            {results.length === 0 && <li className={s.noResults}>No applications match “{query}”.</li>}
          </ul>
          </div>
          <p className={s.launcherStatus} role="status">{notice || NOTES[mode]}</p>
        </div>
      </Reveal>

      <Reveal className={s.menuDemo} step={1}>
        <div className={s.menuStage} role="group" aria-label={`Menu preview: ${menu.caption}`} tabIndex={0}>
          <div key={menuIndex} className={`${s.menu} ${menu.anchor ? "" : s.barMenu}`} aria-hidden="true">
            {menu.items.map((item, i) => item === "-" ? <hr key={i}/> : (() => {
              const label = item.replace(/^[✓>]/, "");
              const hot = label === menu.hover;
              return <span key={i} className={`${s.menuItem} ${hot ? s.menuHover : ""}`}>
                {item.startsWith("✓") && <span className={s.tick}>✓</span>}{label}{label === "Force Quit" && <kbd className={s.optionKey}>⌥</kbd>}
                {item.startsWith(">") && <span className={s.chevron}>›</span>}
                {hot && menu.sub.length > 0 && <span className={`${s.menu} ${s.submenu}`}>{menu.sub.map(subItem => <span key={subItem} className={s.menuItem}>{subItem.startsWith("✓") && <span className={s.tick}>✓</span>}{subItem.replace("✓", "")}</span>)}</span>}
              </span>;
            })())}
          </div>
          {menu.anchor ? <Image className={s.menuAnchor} src={`/assets/apps/${menu.anchor}.png`} alt="" width={56} height={56} unoptimized/> : <span className={s.miniDock} aria-hidden="true"/>}
          <div className={s.menuChoices} role="group" aria-label="Menu examples">{MENUS.map((_, i) => <button key={i} type="button" aria-pressed={i === menuIndex} onClick={() => setMenuIndex(i)}>{["App", "Option key", "Dock"][i]}</button>)}</div>
        </div>
        <h3>Menus that feel like a Mac.</h3>
        <p key={menuIndex} className={s.titleSwap}>{menu.caption}</p>
      </Reveal>
    </div>
  </section>;
}
