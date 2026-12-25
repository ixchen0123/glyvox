const repository = "https://github.com/ixchen0123/glyvox";

// `PUBLIC_SITE_ENV=dev` builds the development site (dev.glyvox.com, `pnpm
// deploy:dev`): every page is noindex. Production builds leave it unset.
export const siteEnvironment: "production" | "dev" =
  import.meta.env.PUBLIC_SITE_ENV === "dev" ? "dev" : "production";

// Public ownership tokens of Google Search Console and Bing Webmaster Tools.
// Both services check them again later, so every production build carries them.
export const siteVerification = {
  google: "1Opd87BuxHuk7-KPpeCh8LoUS7mv2tKUM1weFADfhpI",
  bing: "C49BD412FCEA600566733014E1695A03",
};

export const siteLinks = {
  source: repository,
  delivery:
    repository + "/blob/main/docs/automation.md#sending-after-the-paste-ad-104",
  build: `${repository}#build-from-source`,
  // The glyvox command's full reference.
  commandLine: `${repository}/blob/main/docs/cli.md`,
  // Homebrew's own pages about an app that is already installed and one that updates itself.
  homebrewAdopt:
    "https://docs.brew.sh/Tips-and-Tricks#adopt-a-manually-installed-app-as-a-cask",
  homebrewUpdates:
    "https://docs.brew.sh/FAQ#how-does-brew-upgrade-handle-apps-that-update-themselves",
  issues: `${repository}/issues`,
  // The issue form chooser (.github/ISSUE_TEMPLATE): bug report or feature request.
  newIssue: `${repository}/issues/new/choose`,
  releases: `${repository}/releases`,
  // The signed DMG of the latest published release. Glyvox is free (the
  // 2026-12-17 decision): this is the only download, with no account,
  // license key or trial.
  download: `${repository}/releases/latest/download/Glyvox.dmg`,
};

// Link to the repository's GPL-3.0-only license.
export const license: { name: string; url: string } | null = {
  name: "License",
  url: `${repository}/blob/main/LICENSE`,
};
