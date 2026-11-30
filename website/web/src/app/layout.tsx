import type { Metadata, Viewport } from "next";
import { sharedOpenGraph } from "@/lib/metadata";
import "./globals.scss";

export const metadata: Metadata = {
  metadataBase: new URL("https://dockgrove.com"),
  title: {
    default: "DockGrove — Everything within reach.",
    template: "%s — DockGrove",
  },
  description:
    "A calmer space for your Mac. DockGrove brings apps, useful widgets, AI usage and window controls into one beautifully considered Dock. A commercial release in preparation.",
  icons: { icon: [{ url: "/favicon-v2.png", type: "image/png", sizes: "32x32" }], apple: [{ url: "/apple-touch-icon.png", sizes: "180x180" }] },
  openGraph: {
    ...sharedOpenGraph,
    title: "DockGrove — Everything within reach.",
    url: "https://dockgrove.com/",
  },
};

export const viewport: Viewport = {
  width: "device-width",
  initialScale: 1,
  themeColor: [
    { media: "(prefers-color-scheme: light)", color: "#f7f8fa" },
    { media: "(prefers-color-scheme: dark)", color: "#15181d" },
  ],
  colorScheme: "light dark",
};

export default function RootLayout({ children }: { children: React.ReactNode }) {
  return (
    <html lang="en">
      <body>{children}</body>
    </html>
  );
}
