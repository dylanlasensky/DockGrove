import Link from "next/link";
import { API_ENABLED } from "@/lib/commerce";
import type { Metadata } from "next";
import DocumentPage from "@/components/commerce/DocumentPage";
import PurchaseFlow from "@/components/commerce/PurchaseFlow";
import { sharedOpenGraph } from "@/lib/metadata";
import { button, h1, p } from "@/components/commerce/classes";

const title = "Your purchase — DockGrove";

export const metadata: Metadata = {
  title: { absolute: title },
  alternates: { canonical: "/purchase" },
  openGraph: { ...sharedOpenGraph, title, url: "/purchase" },
};

export default function PurchasePage() {
  return (
    <DocumentPage>
      <h1 className={h1}>{API_ENABLED ? "Your purchase" : "DockGrove availability"}</h1>
      {API_ENABLED ? <PurchaseFlow /> : (
        <>
          <p className={p}>Public purchases will open with the commercial release of DockGrove.</p>
          <Link className={button} href="/#download">View release details</Link>
        </>
      )}
    </DocumentPage>
  );
}
