"use client";

import {useId, useRef, useState} from "react";
import {flushSync} from "react-dom";
import s from "./RefinedLanding.module.scss";

export default function CompanionRoomPreview() {
  const dialog = useRef<HTMLDialogElement>(null);
  const opener = useRef<HTMLButtonElement>(null);
  const [open, setOpen] = useState(false);
  const description = useId();

  function closePreview() {
    const modal = dialog.current;
    if (!modal?.open) return;
    modal.querySelector("video")?.pause();
    // A native dialog can reopen before its queued close event fires.
    flushSync(() => setOpen(false));
    modal.close();
    opener.current?.focus({preventScroll: true});
  }

  return <>
    <button ref={opener} type="button" className={s.roomLink} aria-haspopup="dialog" onClick={() => {
      dialog.current?.showModal();
      setOpen(true);
    }}>See inside the playroom <span aria-hidden="true">↗</span></button>
    <dialog ref={dialog} className={s.roomDialog} aria-label="Inside the playroom" onCancel={event => {
      event.preventDefault();
      closePreview();
    }}>
      <header><h3>Inside the playroom</h3><button type="button" onClick={closePreview}>Close</button></header>
      {open && <video controls playsInline preload="none" width="784" height="528" poster="/assets/companion-room.webp"
        aria-label="Pepper in the DockGrove app" aria-describedby={description}>
        <source src="/assets/companion-room.mp4" type="video/mp4"/>
        <a href="/assets/companion-room.mp4">Open the playroom recording</a>
      </video>}
      <p id={description}>Pepper, a tuxedo cat, drinks from the water bowl, chases a ribbon ball and curls up in bed. This 17-second recording is silent.</p>
    </dialog>
  </>;
}
