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
    `- Download: a signed DMG of the latest release, notarized by Apple (${siteLinks.download}). It checks for updates once a day and asks before installing; installing them on quit is optional (Settings > Updates).`,
    `- Homebrew: brew install --cask ixchen0123/tap/glyvox installs the same signed app and links the glyvox command (https://github.com/ixchen0123/homebrew-tap).`,
    "- Building from source needs Xcode and gives the same app with every feature; a copy you build does not update itself.",
    `- Latest release: ${version ? `${version.version}, ${version.date}` : "see the changelog"}.`,
    "- Local models can handle both speech and cleanup. Cloud speech sends audio to the selected provider. Cloud cleanup or a hosted CLI sends text. An external destination can have its own data policy.",
    "- Cleanup, called refinement in the app, is optional and off on a new installation (0.35.2 and later). The user chooses the provider and the model; Glyvox has not compared refinement models and recommends none. If refinement fails, a dictation is inserted as the speech model wrote it.",
    "- Review before pasting is optional and turned on per profile. It stops a cursor dictation only when it finds something worth checking: a number, unit, negation, name or code word that cleanup changed, or an uncertain word with speech models that report confidence; Chinese and Japanese are checked too. Each mark sits in the sentence with the cleaned and original wording to pick from; anything else pastes straight away. Audio can be replayed when available and drafts saved. Reviewed text is never auto-sent. A word misheard with confidence that cleanup left unchanged is not marked.",
    "- Profile by app is optional. Choose a separate style for Mail and Terminal. Automatic sending is off by default.",
    "- Workflow: https://glyvox.com/guides/review-dictation-before-pasting/ · Rules: " +
      siteLinks.delivery,
    "- Command line and AI agents (0.33.0 and later, off by default): the glyvox command and its skill for Claude Code and Codex create profiles, transcribe files and folders, and export TXT, JSON, SRT and VTT. Text an agent reads may be sent to the service behind that agent. Guide: https://glyvox.com/guides/let-ai-agents-use-glyvox/ · Reference: " +
      siteLinks.commandLine,
    "- Interface languages: English, Spanish, Japanese, Simplified Chinese and Traditional Chinese.",
  ].join("\n");
}

const targets: Record<LinkTarget, string> = {
  guides: "/guides/",
  downloadGuide: "/guides/free-source-or-official-app/",
  meetingGuide: "/guides/private-meeting-transcription/",
  mixedGuide: "/guides/mixed-chinese-english-dictation/",
  agentGuide: "/guides/dictate-to-claude-code-and-terminals/",
  aiAgentsGuide: "/guides/let-ai-agents-use-glyvox/",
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
