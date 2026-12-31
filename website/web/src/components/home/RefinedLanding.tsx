"use client";

import {useEffect, useRef, useState, useSyncExternalStore, type CSSProperties} from "react";
import Image from "next/image";
import Brand from "@/components/site/Brand";
import {COMPANIONS} from "@/lib/home/companions";
import {useReducedMotion} from "@/hooks/useReducedMotion";
import AppearanceStudio, {accentVars, signature, type Light, type Mood} from "./AppearanceStudio";
import DockSizeShowcase from "./DockSizeShowcase";
import CompanionRoomPreview from "./CompanionRoomPreview";
import LauncherShowcase from "./LauncherShowcase";
import WindowShelfPreview from "./WindowShelfPreview";
import Reveal from "./Reveal";
import MoreSection from "./MoreSection";
import AskSection from "./AskSection";
import ReleaseSection from "./ReleaseSection";
import {useSectionFocus} from "@/hooks/useSectionFocus";
import {ACCENT_PACKS, type Accent} from "@/lib/home/palette";
import s from "./RefinedLanding.module.scss";

const DARK_QUERY="(prefers-color-scheme: dark)";
/** The visitor's appearance, or `null` in static HTML, which cannot know it. */
function usePrefersDark(){
  return useSyncExternalStore<boolean|null>(cb=>{const m=window.matchMedia(DARK_QUERY);m.addEventListener("change",cb);return ()=>m.removeEventListener("change",cb);},()=>window.matchMedia(DARK_QUERY).matches,()=>null);
}
const DOCK_APPS=["finder","messages","safari","discord","vscode"];
const NAV=[{id:"features",label:"Overview"},{id:"widgets",label:"Make it yours"},{id:"companions",label:"Companions"}] as const;

const sheet=(name:string)=>`/assets/pets/${name}.webp`;
const preloadSheet=(name:string)=>{new window.Image().src=sheet(name);};

function Pet({name}: {name:string}) {
  const ref = useRef<HTMLSpanElement>(null);
  const [active, setActive] = useState(false);
  useEffect(() => {
    let visible = false;
    const refresh = () => setActive(visible && !document.hidden);
    const observer = new IntersectionObserver(([entry]) => { visible = entry.isIntersecting; refresh(); });
    if (ref.current) observer.observe(ref.current);
    document.addEventListener("visibilitychange", refresh);
    return () => { observer.disconnect(); document.removeEventListener("visibilitychange", refresh); };
  }, []);
  return <span ref={ref} data-active={active} aria-hidden="true" className={`${s.pet} ${name==="dragon"?s.dragon:""}`} style={{backgroundImage:`url(${sheet(name)})`}}/>;
}
function AppIcons() {
  return <div className={s.apps} role="img" aria-label="Finder, Messages, Safari, Discord and Visual Studio Code">
    {DOCK_APPS.map(name => <Image key={name} src={`/assets/apps/${name}.png`} alt="" width={64} height={64} unoptimized/>)}
  </div>;
}

function UsageFace() {
  return <div className={`${s.tile} ${s.usage}`}>
    <b>Codex</b>
    <span className={s.allowance}><strong>82%</strong> left</span>
    <i aria-hidden="true"><em style={{width: "82%"}}/></i>
  </div>;
}

function FeaturePreview({kind}: {kind: "apps" | "widgets" | "usage"}) {
  return <div className={s.featurePreview} data-kind={kind} aria-hidden="true">
    <div className={s.previewBar}>
      {kind === "apps" && <AppIcons/>}
      {kind === "widgets" && <>
        <div className={`${s.tile} ${s.focus}`}><svg viewBox="0 0 40 40" aria-hidden="true"><circle cx="20" cy="20" r="16" fill="none" stroke="currentColor" opacity=".16" strokeWidth="5"/><circle cx="20" cy="20" r="16" fill="none" stroke="var(--blue)" strokeWidth="5" strokeDasharray="72 101" transform="rotate(-90 20 20)" strokeLinecap="round"/></svg><span><b>25:00</b><small>Focus</small></span></div>
        <div className={`${s.tile} ${s.calendar}`}><b>10:30</b><span>Design review</span></div>
      </>}
      {kind === "usage" && <UsageFace/>}
    </div>
  </div>;
}

function DemoDock({light=false, graphite=false, accent, pet="dragon"}: {light?: Light; graphite?: boolean; accent?: Accent; pet?: string}) {
  const petName = COMPANIONS.find(companion => companion.file === pet)?.ariaName ?? "Companion";
  const [musicPlaying, setMusicPlaying] = useState(true);
  return <div className={`${s.dock} ${light===null?`${s.autoLight} ${s.autoAccent}`:light?s.light:""} ${graphite?s.graphite:""}`} role={accent ? "group" : undefined} aria-label={accent ? "Customized Dock preview" : undefined} style={accent?accentVars(accent,light):undefined}>
    <AppIcons/>
    <span className={s.divider}/>
    <UsageFace/>
    <div className={`${s.tile} ${s.music}`}><Image src="/assets/apps/spotify.png" alt="Spotify" width={44} height={44} unoptimized/><span><b>Deep focus</b><small>Spotify · Sample playlist</small><button className={s.musicControl} onClick={()=>setMusicPlaying(!musicPlaying)} aria-label={musicPlaying?"Pause Spotify preview":"Play Spotify preview"}><svg width="8" height="8" viewBox="0 0 8 8" fill="currentColor" aria-hidden="true" focusable="false"><path d={musicPlaying ? "M1 0h2v8H1zm4 0h2v8H5z" : "M1 0l7 4-7 4z"}/></svg> {musicPlaying?"Pause":"Play"}</button></span></div>
    <div className={`${s.tile} ${s.cpu}`}><span className={s.usageRow}><b>CPU</b><span>18%</span></span><svg viewBox="0 0 100 28" aria-hidden="true"><path d="M0 24 L8 22 L14 23 L20 16 L26 19 L32 10 L38 16 L44 13 L50 17 L56 8 L62 14 L68 12 L74 19 L80 15 L86 20 L92 17 L100 19" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinejoin="round"/></svg><small>System activity</small></div>
    <div key={pet} className={`${s.tile} ${s.dockPet}`} role="img" aria-label={`${petName} in a companion widget`}><Pet name={pet}/></div>
    <WindowShelfPreview/>
  </div>;
}
export default function RefinedLanding(){
  const reduced=useReducedMotion();
  const [paused,setPaused]=useState(false);
  const [mood,setMoodPick]=useState<Mood>("Automatic");
  const moving=!paused&&!reduced;
  const [{packIndex, accent}, setPalette] = useState(() => ({packIndex: 0, accent: signature(ACCENT_PACKS[0])}));
  const pickPack = (index: number) => setPalette({packIndex: index, accent: signature(ACCENT_PACKS[index])});
  const [petIndex,setPetIndex]=useState(0);
  const prefersDark=usePrefersDark();
  const focus=useSectionFocus([...NAV.map(n=>n.id)]);
  const light:Light=mood==="Automatic"?null:mood==="Pearl";
  const [menu,setMenu]=useState(false);
  const menuButton=useRef<HTMLButtonElement>(null);
  const navigation=useRef<HTMLElement>(null);
  useEffect(()=>{
    if(!menu)return;
    // On the document: Safari does not focus a clicked button, so focus may be outside the nav.
    const close=(event:KeyboardEvent)=>{if(event.key==="Escape"&&!event.defaultPrevented){event.preventDefault();setMenu(false);menuButton.current?.focus();}};
    const dismissOutside=(event:Event)=>{if(event.target instanceof Node&&!navigation.current?.contains(event.target))setMenu(false);};
    document.addEventListener("keydown",close);
    document.addEventListener("focusin",dismissOutside);
    document.addEventListener("pointerdown",dismissOutside);
    return ()=>{
      document.removeEventListener("keydown",close);
      document.removeEventListener("focusin",dismissOutside);
      document.removeEventListener("pointerdown",dismissOutside);
    };
  },[menu]);
  const chosen=COMPANIONS[petIndex];
  const pet=chosen.file;
  return <div className={`home-theme ${s.page}`} data-motion={moving?"on":"off"} style={{"--blue":"#3478f6"} as CSSProperties}>
    <a href="#main" className={s.skip}>Skip to content</a>
    <header className={s.header}>
      <nav ref={navigation} aria-label="Main navigation">
        <Brand href="#top"/>
        <button ref={menuButton} type="button" className={s.menu} aria-label="Toggle navigation" aria-expanded={menu} aria-controls="main-navigation-links" onClick={()=>setMenu(!menu)}>☰</button>
        <div id="main-navigation-links" className={`${s.navLinks} ${menu?s.open:""}`}>
          {NAV.map(n=><a key={n.id} href={`#${n.id}`} className={focus===n.id?s.navActive:""} aria-current={focus===n.id?"location":undefined} onClick={()=>setMenu(false)}>{n.label}</a>)}
          <a className={s.mobileReleaseLink} href="#download" onClick={()=>setMenu(false)}>Release details</a>
        </div>
        <a className={s.button} href="#download">Release details</a>
      </nav>
    </header>
    <main id="main" tabIndex={-1}>
      <section id="top" className={s.hero}>
        <div className={s.stage} role="group" aria-label="Interactive Dock illustration with sample data"><Image className={s.stageArt} src="/assets/silver-flow.webp" alt="" fill fetchPriority="high" loading="eager" unoptimized/><DemoDock/><div className={s.stageCaption}><span>Select the overlapping windows to explore.</span><button onClick={()=>setPaused(!paused)} aria-pressed={paused}>{paused?"Play motion":"Pause motion"}</button></div></div>
        <div className={s.heroCopy}><h1>Your Mac.<br/>Everything within reach.</h1><p className={s.lead}>Launch apps, restore windows, and check your AI limits from one customizable Dock.</p><div className={s.actions}><a className={s.button} href="#launcher">Customize the Dock</a><a className={s.playLink} href="#features">Explore features <span aria-hidden="true">↓</span></a></div><p className={s.fine}>For macOS 14 and later · Apple silicon &amp; Intel</p></div>
      </section>
      <section id="features" className={s.features}><Reveal className={s.sectionHeading}><h2>Your workspace at a glance.</h2></Reveal><div className={s.cards}>
        <Reveal step={0}><article><FeaturePreview kind="apps"/><h3>Your favorite apps</h3><p>Pin your essentials, search your applications, and arrange things your way.</p></article></Reveal>
        <Reveal step={1}><article><FeaturePreview kind="widgets"/><h3>Widgets for the workday</h3><p>Keep time, events, notes, and your next small task in view.</p></article></Reveal>
        <Reveal step={2}><article id="intelligence"><FeaturePreview kind="usage"/><h3>AI usage at a glance</h3><p>See your remaining Codex allowance before you start your next task.</p></article></Reveal>
      </div></section>
      <LauncherShowcase/>
      <section id="widgets" className={s.workspace}><div className={s.workspaceInner}><Reveal><h2>Set the tone.</h2><p>Pick a finish and an accent for your Dock, or let it follow your Mac’s appearance.</p><div className={light===null?s.autoAccent:undefined} style={accentVars(accent,light)}><AppearanceStudio mood={mood} onPickMood={setMoodPick} packIndex={packIndex} onPickPack={pickPack} accent={accent} onPickAccent={color => setPalette({packIndex, accent: color})} light={light}/></div></Reveal><Reveal step={1} className={s.workspaceDocks}><DemoDock light={light} graphite={mood==="Graphite"} accent={accent} pet={pet}/><p>{mood}{mood==="Automatic"&&prefersDark!==null?` (${prefersDark?"dark":"light"} right now)`:""} · {accent.name} · {chosen.heading}. Sample data.</p></Reveal></div></section>
      <section id="companions" className={s.companions}><div className={s.companionIntro}><Reveal><h2>A little company.<br/>A lot of character.</h2><p>Choose one of nine companions for your Dock. Open their room to share a snack, toss a ball or tuck them in.</p><CompanionRoomPreview/></Reveal>
        <Reveal step={1}><div className={s.petShow} role="group" aria-label="Choose a companion">
          <div className={s.petSpotlight}><div key={pet} className={s.petHero}><Pet name={pet}/></div><div aria-live="polite" aria-atomic="true"><div key={pet} className={s.petCaption}><b>{chosen.heading}</b><span>{chosen.tagline}</span></div></div></div>
          <div id="companion-choices" className={s.petStrip}>{COMPANIONS.map((c,i)=><button key={c.file} type="button" aria-label={`Show ${c.heading}`} aria-current={i===petIndex} className={i===petIndex?s.selectedPet:""} onClick={()=>setPetIndex(i)} onPointerEnter={()=>preloadSheet(c.file)} onFocus={()=>preloadSheet(c.file)}><div><Image className={s.petThumb} src={`/assets/pets/${c.file}-thumb.webp`} alt="" width={192} height={192} unoptimized/></div></button>)}</div>
        </div></Reveal></div></section>
      <section className={s.extraPreviews} aria-labelledby="extra-previews-title">
        <h2 id="extra-previews-title">More ways to make it yours.</h2>
        <p>Adjust the Dock’s size or browse the full widget library.</p>
        <details className={s.previewDetails}><summary>Preview Dock size and layout</summary><DockSizeShowcase/></details>
        <details className={s.previewDetails}><summary>Browse the widget library</summary><MoreSection/></details>
      </section>
      <AskSection/>
      <ReleaseSection/>
    </main><Reveal><footer className={s.footer}><Brand href="#top"/><p>Apps. Widgets. A little company.</p><div><a href="/privacy">Privacy</a><a href="#questions">FAQ</a><a href="/terms">Terms</a><a href="/accessibility">Accessibility</a><a href="/support">Support</a></div></footer></Reveal>
  </div>;
}
