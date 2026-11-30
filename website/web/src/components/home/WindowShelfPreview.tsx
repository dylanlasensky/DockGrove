"use client";

import {useEffect, useId, useLayoutEffect, useRef, useState} from "react";
import s from "./RefinedLanding.module.scss";

const SAMPLES = [
  {id: "finder", app: "Finder", title: "Current project", minimized: false},
  {id: "notes", app: "Notes", title: "A good idea", minimized: true},
  {id: "safari", app: "Safari", title: "Research", minimized: false},
];

export default function WindowShelfPreview() {
  const root = useRef<HTMLDivElement>(null);
  const trigger = useRef<HTMLButtonElement>(null);
  const searchField = useRef<HTMLInputElement>(null);
  const preview = useRef<HTMLDivElement>(null);
  const resultsList = useRef<HTMLDivElement>(null);
  const dialogID = useId();
  const listID = useId();
  const restoreFocus = useRef(false);
  const close = () => { restoreFocus.current = true; setOpen(false); };
  const [open, setOpen] = useState(false);
  useLayoutEffect(() => {
    const panel = preview.current;
    if (!open || !panel || typeof panel.showPopover !== "function") return;
    const viewport = window.visualViewport;
    const fit = () => {
      const height = viewport?.height ?? window.innerHeight;
      if (height > 600) {
        if (panel.hasAttribute("popover")) { panel.hidePopover(); panel.removeAttribute("popover"); }
        return;
      }
      // A landscape phone or the onscreen keyboard can leave too little room beside the Dock.
      const width = viewport?.width ?? window.innerWidth;
      panel.style.setProperty("--shelf-height", height + "px");
      panel.style.setProperty("--shelf-width", width + "px");
      panel.style.setProperty("--shelf-center-y", ((viewport?.offsetTop ?? 0) + height / 2) + "px");
      panel.style.setProperty("--shelf-center-x", ((viewport?.offsetLeft ?? 0) + width / 2) + "px");
      if (!panel.hasAttribute("popover")) { panel.popover = "manual"; panel.showPopover(); }
    };
    fit();
    window.addEventListener("resize", fit);
    viewport?.addEventListener("resize", fit);
    viewport?.addEventListener("scroll", fit);
    return () => {
      window.removeEventListener("resize", fit);
      viewport?.removeEventListener("resize", fit);
      viewport?.removeEventListener("scroll", fit);
    };
  }, [open]);
  useEffect(() => {
    if (!open && restoreFocus.current) { restoreFocus.current = false; trigger.current?.focus(); }
  }, [open]);
  useEffect(() => {
    if (!open) return;
    searchField.current?.focus({preventScroll: true});
    const outside = (event: PointerEvent) => { if (!root.current?.contains(event.target as Node)) setOpen(false); };
    const blur = () => setOpen(false);
    document.addEventListener("pointerdown", outside);
    window.addEventListener("blur", blur);
    return () => { document.removeEventListener("pointerdown", outside); window.removeEventListener("blur", blur); };
  }, [open]);
  const [query, setQuery] = useState("");
  const [filter, setFilter] = useState<"All" | "Minimized" | "Open">("All");
  const [windows, setWindows] = useState(SAMPLES);
  const [notice, setNotice] = useState("");
  const [selectedID, setSelectedID] = useState<string | null>(null);
  const matches = windows.filter(window => (filter === "All" || window.minimized === (filter === "Minimized")) && `${window.app} ${window.title}`.toLowerCase().includes(query.trim().toLowerCase()));
  const selectedIndex = Math.max(0, matches.findIndex(item => item.id === selectedID));
  const selected = matches[selectedIndex];
  const activeOptionID = selected ? `${listID}-${selected.id}` : undefined;
  useLayoutEffect(() => {
    const list = resultsList.current;
    const row = activeOptionID && document.getElementById(activeOptionID);
    if (!open || !list || !row) return;
    const revealSelection = () => {
      if (!preview.current?.hasAttribute("popover")) return;
      const bounds = list.getBoundingClientRect();
      const option = row.getBoundingClientRect();
      if (option.top < bounds.top) list.scrollTop += option.top - bounds.top;
      else if (option.bottom > bounds.bottom) list.scrollTop += option.bottom - bounds.bottom;
    };
    revealSelection();
    // Rotation and the onscreen keyboard can finish resizing after an arrow key.
    const resize = new ResizeObserver(revealSelection);
    resize.observe(list);
    return () => resize.disconnect();
  }, [open, activeOptionID]);

  const activate = (item: typeof SAMPLES[number]) => {
    setWindows(previous => previous.map(window => window.id === item.id ? {...window, minimized: false} : window));
    setNotice(`${item.app} window ${item.minimized ? "restored" : "brought forward"} in this sample.`);
    searchField.current?.focus({preventScroll: true});
  };
  return <div ref={root} className={s.windowControl} onKeyDown={event => {
    if (event.nativeEvent.isComposing || event.nativeEvent.keyCode === 229) return;
    if (open && event.key === "Escape") { event.preventDefault(); close(); }
    // Pointer dismissal is handled separately: macOS may blur an input before
    // firing a button click, so closing on blur would swallow that click.
    if (open && event.key === "Tab") requestAnimationFrame(() => { if (!root.current?.contains(document.activeElement)) setOpen(false); });
  }}>
    <button ref={trigger} type="button" aria-haspopup="dialog" aria-controls={open ? dialogID : undefined} className={s.windowShelfButton} title="Open and minimized windows" aria-label="Show open and minimized sample windows" aria-expanded={open} onClick={() => setOpen(!open)}>
      <svg viewBox="0 0 28 28" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
        <path d="M5.4 18.7H4.2c-1 0-1.8-.8-1.8-1.8V5.7c0-1 .8-1.8 1.8-1.8h13.2c1 0 1.8.8 1.8 1.8v1.2"/>
        <rect x="8" y="9" width="17.5" height="14.5" rx="2.2"/>
        <path d="M11.4 12.7h.1m2.5 0h.1m2.5 0h.1" strokeWidth="1.6"/>
      </svg>
    </button>
    {open && <div ref={preview} id={dialogID} className={s.windowPreview} role="dialog" aria-label="Sample window shelf" tabIndex={-1}>
      <header><b>Your windows</b><button type="button" aria-label="Close sample window shelf" onClick={close}>×</button></header>
      <input ref={searchField} role="combobox" aria-autocomplete="list" aria-expanded={matches.length > 0}
        aria-controls={listID} aria-activedescendant={activeOptionID}
        aria-label="Search sample windows" aria-describedby={`${listID}-hint`}
        placeholder="Search apps or windows" value={query}
        onChange={event => { setQuery(event.target.value); setSelectedID(null); setNotice(""); }}
        onKeyDown={event => {
          if (!selected || event.nativeEvent.isComposing || event.nativeEvent.keyCode === 229 ||
              event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return;
          if (event.key === "Enter") { event.preventDefault(); activate(selected); }
          if (event.key === "ArrowDown" || event.key === "ArrowUp") {
            event.preventDefault();
            const delta = event.key === "ArrowDown" ? 1 : -1;
            const next = matches[Math.max(0, Math.min(matches.length - 1, selectedIndex + delta))];
            setSelectedID(next.id);
          }
        }}/>
      <span id={`${listID}-hint`} className="sr-only">Use the arrow keys to choose a window, then press Return.</span>
      <div className={s.windowFilters}>{(["All", "Minimized", "Open"] as const).map(option =>
        <button type="button" key={option} aria-pressed={filter === option}
          onClick={() => { setFilter(option); setSelectedID(null); setNotice(""); }}>{option}</button>)}</div>
      <div ref={resultsList} id={listID} className={s.windowRows} role="listbox" aria-label="Matching windows" hidden={!matches.length}>
        {matches.map(item => <button type="button" role="option" tabIndex={-1} key={item.id} id={`${listID}-${item.id}`}
          aria-selected={selected?.id === item.id} onClick={() => activate(item)}>
          <span><b>{item.title}</b><small>{item.app}</small></span><em>{item.minimized ? "Minimized" : "Open"}</em>
        </button>)}
      </div>
      {!matches.length && <p>No matching windows.</p>}
      <p role="status">{notice || "Sample windows. Select a window to restore it."}</p>
    </div>}
  </div>;
}
