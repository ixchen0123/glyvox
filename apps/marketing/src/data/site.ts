const repository = "https://github.com/ixchen0123/glyvox";

// `PUBLIC_SITE_ENV=dev` builds the development site (dev.glyvox.com, `pnpm
// deploy:dev`): every page is noindex. Production builds leave it unset.
export const siteEnvironment: "production" | "dev" =
  import.meta.env.PUBLIC_SITE_ENV === "dev" ? "dev" : "production";

export const siteLinks = {
  source: repository,
  delivery:
    repository + "/blob/main/docs/automation.md#sending-after-the-paste-ad-104",
  build: `${repository}#build-from-source`,
  // The glyvox command's full reference.
  commandLine: `${repository}/blob/main/docs/cli.md`,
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
