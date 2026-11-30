"use client";

import Link from "next/link";
import { useEffect, useRef, useState, type FormEvent } from "react";
import {
  API_ENABLED,
  assertLicense,
  completeRecovery,
  errorMessage,
  RECOVERY_DEFAULT_MESSAGE,
  RECOVERY_REQUESTED_MESSAGE,
  RECOVERY_RESTORED_MESSAGE,
  RECOVERY_VERIFYING_MESSAGE,
  recoveryToken,
  requestRecovery,
} from "@/lib/commerce";
import LicensePanel from "./LicensePanel";
import { button, cardButton, formCard, full, input, label, p, statusMessage } from "./classes";

export default function RecoveryFlow() {
  // Effect replay subscribes to the same redemption. A later visit starts fresh.
  const redemption = useRef<ReturnType<typeof completeRecovery> | null>(null);
  const [status, setStatus] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [license, setLicense] = useState("");

  useEffect(() => {
    let current = true;
    let revision = 0;
    function readLink() {
      const token = recoveryToken(window.location.hash);
      if (token) {
        history.replaceState(history.state, "", window.location.pathname + window.location.search);
        if (API_ENABLED) redemption.current = completeRecovery(token);
      }
      if (!redemption.current) return;
      const request = ++revision;
      setStatus(RECOVERY_VERIFYING_MESSAGE);
      setLicense("");
      redemption.current.then((result) => {
        if (!current || request !== revision) return;
        setLicense(assertLicense(result.licenseKey));
        setStatus(RECOVERY_RESTORED_MESSAGE);
      }).catch((error) => {
        if (current && request === revision) setStatus(errorMessage(error));
      });
    }
    readLink();
    window.addEventListener("hashchange", readLink);
    return () => {
      current = false;
      window.removeEventListener("hashchange", readLink);
    };
  }, []);

  if (!API_ENABLED) {
    return (
      <>
        <p className={p}>License recovery will be available here when public purchases open.</p>
        <Link className={button} href="/support#purchases">Purchase support</Link>
      </>
    );
  }

  async function onSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const email = new FormData(event.currentTarget).get("email");
    setBusy(true);
    setStatus("Requesting recovery…");
    try {
      await requestRecovery(typeof email === "string" ? email : "");
      setStatus(RECOVERY_REQUESTED_MESSAGE);
    } catch (error) {
      setStatus(errorMessage(error));
    } finally {
      setBusy(false);
    }
  }

  return (
    <div className={formCard}>
      <form id="recovery-form" method="post" action="/api/recover" onSubmit={onSubmit}>
        <label className={label} htmlFor="recovery-email">
          Purchase email
        </label>
        <input
          className={input}
          id="recovery-email"
          name="email"
          type="email"
          autoComplete="email"
          required
          maxLength={254}
          placeholder="you@example.com"
        />
        <button
          className={`${cardButton} ${full}`}
          id="recover-button"
          type="submit"
          disabled={busy}
        >
          Send recovery instructions
        </button>
      </form>
      <p id="recovery-status" className={statusMessage} role="status">
        {status ?? RECOVERY_DEFAULT_MESSAGE}
      </p>
      {license && <LicensePanel license={license} />}
    </div>
  );
}
