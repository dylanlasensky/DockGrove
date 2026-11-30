"use client";

import {useEffect, useMemo, useRef, useState, type CSSProperties} from "react";
import Image from "next/image";
import Reveal from "./Reveal";
import s from "./Showcase.module.scss";

type App = {name: string; artwork: string; alias?: string};

const APPS: App[] = [
  {name: "Finder", artwork: "finder.png"}, {name: "Safari", artwork: "safari.png"}, {name: "Notes", artwork: "notes.png"},
  {name: "Calendar", artwork: "calendar.png"}, {name: "Messages", artwork: "messages.png"}, {name: "Discord", artwork: "discord.png"},
  {name: "Visual Studio Code", artwork: "vscode.png", alias: "vscode"}, {name: "Spotify", artwork: "spotify.png"}, {name: "Mail", artwork: "mail.webp"},
  {name: "Music", artwork: "music.webp"}, {name: "Photos", artwork: "photos.webp"}, {name: "Maps", artwork: "maps.webp"},
  {name: "Terminal", artwork: "terminal.webp"}, {name: "Preview", artwork: "preview.webp"}, {name: "Xcode", artwork: "xcode.webp"},
];
const PINNED = ["Finder", "Safari", "Notes", "Calendar"];

type Mode = "launch" | "add" | "replace";
const NOTES: Record<Mode, string> = {launch: "Choose an app to open in the preview.", add: "Choose an app to pin. A check marks apps already in the preview Dock.", replace: "Pick a pinned app above, then choose its replacement."};
const TITLES: Record<Exclude<Mode, "replace">, string> = {launch: "Applications", add: "Add an app to the Dock"};

const MENUS = [
  {anchor: "safari", items: ["✓Start Page", "DockGrove — Release notes", "-", ">Options", "Show All Windows", "Hide", "Quit", "-", "Replace app…", "Remove from Dock"], hover: "Options", sub: ["✓Keep in Dock", "Show in Finder"], caption: "Right-click an app: windows, Options, Hide and Quit."},
  {anchor: "safari", items: ["✓Start Page", "DockGrove — Release notes", "-", ">Options", "Show All Windows", "Hide", "Force Quit", "-", "Replace app…", "Remove from Dock"], hover: "Force Quit", sub: [], caption: "Hold Option and Quit becomes Force Quit."},
  {anchor: "", items: ["Turn Hiding On", ">Position on Screen", "-", "Restore Apple Dock…", "Dock Settings…"], hover: "Position on Screen", sub: ["✓Bottom", "Top", "Floating"], caption: "Right-click the Dock: hiding, position, Apple’s Dock and settings."},
];

function AppIcon({app}: {app: App}) {
  return <Image src={`/assets/apps/${app.artwork}`} alt="" width={56} height={56} unoptimized/>;
}

function matchingApps(query: string) {
  const text = query.trim().toLowerCase().replace(/\s+/g, " ");
  if (!text) return APPS;
  const compact = text.replaceAll(" ", "");
  const prefixes = text.split(" ").sort((a, b) => b.length - a.length);
  return APPS.filter(app => {
    const name = app.name.toLowerCase();
    if (name.includes(text) || app.alias?.includes(compact)) return true;
    if (prefixes.length === 1) return false;
    const words = name.split(" ");
    return prefixes.every(prefix => {
      const index = words.findIndex(word => word.startsWith(prefix));
      if (index < 0) return false;
      words.splice(index, 1);
      return true;
    });
  });
}

export default function LauncherShowcase() {
  const [mode, setMode] = useState<Mode>("add");
  const [menuIndex, setMenuIndex] = useState(0);
  const [query, setQuery] = useState("");
  const [pinned, setPinned] = useState(PINNED);
  const [notice, setNotice] = useState("");
  const [replacementSlot, setReplacementSlot] = useState(1);
  const replacement = pinned[replacementSlot];
  const strip = useRef<HTMLDivElement>(null);
  const search = useRef<HTMLInputElement>(null);
  const changedSlot = useRef<number | null>(null);
  useEffect(() => {
    const rail = strip.current;
    const slot = changedSlot.current;
    if (!rail || slot === null) return;
    changedSlot.current = null;
    const button = rail.children[slot] as HTMLButtonElement;
    if (button.offsetLeft < rail.scrollLeft) rail.scrollLeft = button.offsetLeft;
    else if (button.offsetLeft + button.offsetWidth > rail.scrollLeft + rail.clientWidth) {
      rail.scrollLeft = button.offsetLeft + button.offsetWidth - rail.clientWidth;
    }
  }, [pinned]);
  const results = useMemo(() => matchingApps(query), [query]);
  const menu = MENUS[menuIndex];
  function chooseApp(app: App) {
    if (mode === "launch") {
      setNotice(`${app.name} opened in this preview.`);
    } else if (pinned.includes(app.name)) {
      setNotice(`${app.name} is already in the preview Dock.`);
    } else if (mode === "add") {
      changedSlot.current = pinned.length;
      setPinned([...pinned, app.name]);
      setNotice(`${app.name} added to the preview Dock.`);
    } else {
      changedSlot.current = replacementSlot;
      setPinned(pinned.map((name, index) => index === replacementSlot ? app.name : name));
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
              {(["launch", "add", "replace"] as Mode[]).map(m => <button key={m} type="button" aria-pressed={mode === m} onClick={() => { setQuery(""); setNotice(""); setMode(m); }}>{m === "launch" ? "Open" : m === "add" ? "+ Add" : "Replace"}</button>)}
            </div>
          </div>
          <div className={s.previewPins} role="group" aria-label="Your preview Dock">
            <span className={s.pinLabel}>Your preview Dock</span>
            <div className={s.pinStrip} ref={strip}>
              {pinned.map((name, index) => {
                const app = APPS.find(candidate => candidate.name === name)!;
                return <button key={index} type="button" title={`Replace ${name}`} aria-label={`Replace ${name}`}
                  aria-pressed={mode === "replace" && index === replacementSlot}
                  onClick={event => {
                    setMode("replace");
                    setReplacementSlot(index);
                    setNotice("");
                    setQuery("");
                    if (event.detail === 0) search.current?.focus({preventScroll: true});
                  }}><AppIcon app={app}/></button>;
              })}
            </div>
          </div>
          <form className={s.search} role="search" onSubmit={event => { event.preventDefault(); if (results[0]) chooseApp(results[0]); }}>
            <span aria-hidden="true">⌕</span>
            <input ref={search} type="search" value={query} onChange={e => setQuery(e.target.value)} placeholder="Search" aria-label="Search applications"/>
          </form>
          <div className={s.appsPanel}>
          <ul className={s.appGrid}>
            {results.map((app, i) => {
              const inDock = mode !== "launch" && pinned.includes(app.name);
              return <li key={app.name} style={{"--i": i} as CSSProperties} className={inDock ? s.inDock : ""}>
                <button type="button" onClick={() => chooseApp(app)} aria-label={inDock ? `${app.name}, already pinned` : `${mode === "launch" ? "Open" : mode === "add" ? "Pin" : `Replace ${replacement} with`} ${app.name}`}>
                <span className={s.appIcon}>
                  <AppIcon app={app}/>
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
