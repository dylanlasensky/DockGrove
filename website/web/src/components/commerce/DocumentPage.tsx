import type { ReactNode } from "react";
import Link from "next/link";
import SkipLink from "@/components/site/SkipLink";
import { API_ENABLED } from "@/lib/commerce";
import PreviewBanner from "@/components/site/PreviewBanner";
import Brand from "@/components/site/Brand";
import { document, link, p } from "./classes";

/** `<main class="section document">` chrome shared by the purchase and recover pages. */
export default function DocumentPage({ children }: { children: ReactNode }) {
  return (
    <>
      <SkipLink />
      {API_ENABLED && <PreviewBanner />}
      <main className={document} id="main" tabIndex={-1}>
        <Brand />
        {children}
        <p className={p}>
          <Link className={link} href="/">
            ← Back to DockGrove
          </Link>{" "}
          ·{" "}
          <Link className={link} href="/support">
            Support
          </Link>{" "}
          ·{" "}
          <Link className={link} href="/privacy">
            Privacy
          </Link>
        </p>
      </main>
    </>
  );
}
