import { API_ENABLED } from "@/lib/commerce";
import type { Metadata } from "next";
import DocumentPage from "@/components/commerce/DocumentPage";
import RecoveryFlow from "@/components/commerce/RecoveryFlow";
import { sharedOpenGraph } from "@/lib/metadata";
import { fine, h1, p } from "@/components/commerce/classes";

const title = "Restore purchase — DockGrove";

export const metadata: Metadata = {
  title: { absolute: title },
  alternates: { canonical: "/recover" },
  openGraph: { ...sharedOpenGraph, title, url: "/recover" },
};

export default function RecoverPage() {
  return (
    <DocumentPage>
      <h1 className={h1}>Restore your license</h1>
      {API_ENABLED && <p className={p}>
        Recover your test license using the email address from checkout. No new
        purchase is needed.
      </p>}
      <RecoveryFlow />
      {API_ENABLED && <p className={fine}>
        Recovery links expire after 15 minutes and can be used once. If you no
        longer have access to your purchase email, contact support without
        sharing your license or payment details in a public issue.
      </p>}
    </DocumentPage>
  );
}
