import type { Metadata, Viewport } from "next";
import RefinedLanding from "@/components/home/RefinedLanding";

export const metadata: Metadata = {
  alternates: { canonical: "https://dockgrove.com/" },
};

// The product page has its own white navigation surface in both appearances.
export const viewport: Viewport = { themeColor: "#ffffff" };

export default function Home() {
  return <RefinedLanding />;
}
