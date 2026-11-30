import Link from "next/link";
import SkipLink from "@/components/site/SkipLink";
import type { Metadata } from "next";
import { sharedOpenGraph } from "@/lib/metadata";

export const metadata: Metadata = {
  title: "Page not found",
  // No canonical or og:url: this page is served at whatever path was missing.
  openGraph: { ...sharedOpenGraph, title: "Page not found — DockGrove" },
};

/** Port of website/public/404.html. */
export default function NotFound() {
  return (
    <>
      <SkipLink />
      <main className="section document" id="main" tabIndex={-1}>
        <Link className="brand" href="/">
          DockGrove
        </Link>
        <h1>A little off course.</h1>
        <p>That page is not here. Your Dock is a little closer to home.</p>
        <Link className="button" href="/">
          Back to DockGrove
        </Link>
      </main>
    </>
  );
}
