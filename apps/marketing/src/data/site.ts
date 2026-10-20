const repository = "https://github.com/ixchen0123/glyvox";

export const siteLinks = {
  source: repository,
  build: `${repository}#build`,
  issues: `${repository}/issues`,
  // Add the owner's confirmed profile URL before showing a donation action.
  buyMeACoffee: "",
  // The production Polar checkout link (scripts/licensing-config.json
  // `checkout_url`). Leave empty while the merchant account is in test mode:
  // until it is set, license actions read "Not on sale yet" and are disabled.
  checkout: "",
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
  id: string;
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
    title: "One Mac",
    price: "$29",
    macs: "one Mac",
  },
  {
    id: "three-macs",
    name: "3 Macs",
    title: "Three Macs",
    price: "$49",
    macs: "up to three Macs",
  },
];

// The licenses' Traditional Chinese (Taiwan) labels, by id. Prices stay the
// US-dollar strings above.
export const licenseLabelsZh: Record<
  string,
  Pick<License, "name" | "title" | "macs">
> = {
  "one-mac": { name: "1 台 Mac", title: "一台 Mac", macs: "一台 Mac" },
  "three-macs": {
    name: "3 台 Mac",
    title: "三台 Mac",
    macs: "最多三台 Mac",
  },
};

// What every license includes, in the order the pricing page lists it. Keep
// each to a few words: the pricing questions carry the details. Both editions
// ship the same app, so dictation and Meetings head both lists.
export const licenseIncludes = [
  "Dictation and Meetings",
  "Every feature, no Xcode",
  "14-day full-feature trial",
  "Updates to the version you buy",
  "Move it between Macs yourself",
];

// The source build's counterpart, beside the licenses on the pricing page.
export const sourceIncludes = [
  "Dictation and Meetings",
  "Every feature, no locks",
  "Needs Xcode to build",
];

export const licenseIncludesZh = [
  "聽寫與會議逐字稿",
  "所有功能，不需要 Xcode",
  "14 天全功能試用",
  "包含所購版本的更新",
  "可自行在 Mac 之間移轉",
];

export const sourceIncludesZh = [
  "聽寫與會議逐字稿",
  "所有功能，沒有鎖住的功能",
  "需要 Xcode 編譯",
];
