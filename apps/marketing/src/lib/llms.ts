import { changelog } from "../data/changelog";
import { license, siteLinks } from "../data/site";
import { href, type Locale } from "../i18n";
import type { LinkTarget, Rich } from "../i18n/messages";

// Plain-text product facts for /llms.txt and /llms-full.txt, from the same
// data the pages use (src/data), so links and versions never drift.

export function productFacts(): string {
  const version = changelog.find((entry) => entry.version);
  return [
    "## Facts",
    "",
    "- Platform: macOS 15 or later on Apple silicon Macs.",
    `- Price: free and open source under GPL-3.0-only (${license?.url ?? siteLinks.source}), with no paid edition, account or license key.`,
    `- Download: a signed DMG of the latest release (${siteLinks.download}) that updates itself from Settings > Updates. It is not notarized yet, so macOS asks once before the first launch.`,
    "- Building from source needs Xcode and gives the same app with every feature; a copy you build does not update itself.",
    `- Latest release: ${version ? `${version.version}, ${version.date}` : "see the changelog"}.`,
    "- Speech recognition and refinement each run on the Mac or with a cloud provider the user chooses, on their own API key stored in the Keychain. With local models, audio and text stay on the Mac.",
    "- Interface languages: English, Spanish, Japanese, Simplified Chinese and Traditional Chinese.",
  ].join("\n");
}

const targets: Record<LinkTarget, string> = {
  guides: "/guides/",
  downloadGuide: "/guides/free-source-or-official-app/",
  meetingGuide: "/guides/private-meeting-transcription/",
  mixedGuide: "/guides/mixed-chinese-english-dictation/",
  agentGuide: "/guides/dictate-to-claude-code-and-terminals/",
  offlineGuide: "/guides/offline-dictation-on-mac/",
  localGuide: "/guides/local-vs-cloud-dictation/",
  comparison: "/guides/compare-mac-dictation-apps/",
};

/** A translated sentence as Markdown, its links absolute. */
export function richText(parts: Rich, locale: Locale, site: URL): string {
  return parts
    .map((part) =>
      typeof part === "string"
        ? part
        : `[${part.text}](${new URL(href(targets[part.link], locale), site).href})`,
    )
    .join("");
}
