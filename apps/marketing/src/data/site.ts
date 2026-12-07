import { checkout_url as productionCheckoutURL } from "../../../../scripts/licensing-config.json";
import { checkout_url as sandboxCheckoutURL } from "../../../../scripts/licensing-sandbox.json";

const repository = "https://github.com/ixchen0123/glyvox";

// `PUBLIC_SITE_ENV=dev` builds the development site (dev.glyvox.com, `pnpm
// deploy:dev`): every page is noindex and license actions open the Polar
// Sandbox checkout from scripts/licensing-sandbox.json, so test purchases
// never reach the production merchant account. Production builds leave it
// unset.
export const siteEnvironment: "production" | "dev" =
  import.meta.env.PUBLIC_SITE_ENV === "dev" ? "dev" : "production";

// The checkout link: the dev site's Polar Sandbox link, production's live
// Polar checkout everywhere else (the owner opened sales on 2026-12-07;
// Cloudflare Access still keeps the site private). Each build carries only
// its own link, checked against the shape Polar generates.
const checkout =
  import.meta.env.PUBLIC_SITE_ENV === "dev"
    ? sandboxCheckoutURL
    : productionCheckoutURL;
const checkoutShape =
  import.meta.env.PUBLIC_SITE_ENV === "dev"
    ? /^https:\/\/sandbox-api\.polar\.sh\/v1\/checkout-links\/polar_cl_[A-Za-z0-9]+\/redirect$/
    : /^https:\/\/buy\.polar\.sh\/polar_cl_[A-Za-z0-9]+$/;
if (!checkoutShape.test(checkout)) {
  throw new Error(
    "The checkout_url in scripts/licensing-*.json is not a Polar checkout link for this build.",
  );
}

export const siteLinks = {
  source: repository,
  build: `${repository}#build`,
  issues: `${repository}/issues`,
  // The issue form chooser (.github/ISSUE_TEMPLATE): bug report or feature request.
  newIssue: `${repository}/issues/new/choose`,
  // GitHub's Watch menu (Custom ▸ Releases) notifies on each release.
  releases: `${repository}/releases`,
  // The Polar checkout link above. An empty value would close sales again:
  // license actions read "Not on sale yet" and are disabled.
  checkout,
};

// Link to the repository's GPL-3.0-only license.
export const license: { name: string; url: string } | null = {
  name: "License",
  url: `${repository}/blob/main/LICENSE`,
};

// The official app's licenses (vault: Strategy/Business Model). Both are
// one-time purchases for personal use with the same features; only the number
// of Macs that can be active at once differs. Prices are in US dollars before
// applicable tax. Change them only when the owner changes the Polar products.
export interface License {
  id: "one-mac" | "three-macs";
  /** The homepage's segmented choice. */
  name: string;
  /** The pricing page's plan title. */
  title: string;
  price: string;
  macs: string;
}

export const licenses: License[] = [
  {
    id: "one-mac",
    name: "1 Mac",
    title: "1 Mac",
    price: "$29",
    macs: "1 Mac",
  },
  {
    id: "three-macs",
    name: "3 Macs",
    title: "3 Macs",
    price: "$49",
    macs: "up to 3 Macs",
  },
];

// Each language's license names and the lists of what every license and
// the source build include are copy, in src/i18n/messages (`license.plans`,
// `pricing.licenseIncludes`, `pricing.sourceIncludes`). Both editions ship
// the same app, so dictation and Transcribe head both lists; the official
// app adds a 14-day full-feature trial, updates to the purchased version
// and moving between Macs, with no Xcode needed.
