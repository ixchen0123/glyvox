import type { APIRoute } from "astro";
import { guides, guidesFor } from "../data/guides";
import { siteLinks } from "../data/site";
import { productFacts } from "../lib/llms";
import { languageName, locales, localizedPath } from "../i18n";
import { pages } from "../locales";
import { messages } from "../i18n/messages";

// Optional navigation for tools that read llms.txt. HTML is authoritative;
// this file is not a ranking signal or a crawler permission mechanism.
export const GET: APIRoute = ({ site }) => {
  if (!site) throw new Error("The site directory requires Astro.site.");
  const url = (path: string) => new URL(path, site).href;
  const facts = productFacts();
  // Every page in every other language, in that language.
  const translated = locales
    .filter((locale) => locale !== "en")
    .map((locale) => {
      const home = messages[locale].home;
      const copy = pages[locale];
      return [
        `## ${languageName[locale]}`,
        "",
        `- [Glyvox](${url(localizedPath("/", locale))}): ${home.description}`,
        `- [${copy.support.heading}](${url(localizedPath("/support/", locale))}): ${copy.support.description}`,
        `- [${copy.changelog.heading}](${url(localizedPath("/changelog/", locale))}): ${copy.changelog.description}`,
        `- [${copy.privacy.heading}](${url(localizedPath("/privacy/", locale))}): ${copy.privacy.description}`,
        `- [${copy.feedback.heading}](${url(localizedPath("/feedback/", locale))}): ${copy.feedback.description}`,
        `- [${copy.hub.heading}](${url(localizedPath("/guides/", locale))}): ${copy.hub.description}`,
        ...guidesFor(locale).map(
          (guide) =>
            `- [${guide.title}](${url(guide.href)}): ${guide.description}`,
        ),
      ].join("\n");
    })
    .join("\n\n");
  return new Response(
    `# Glyvox

> Glyvox is dictation for you and your AI agents: an open-source menu-bar app for Apple silicon Macs running macOS 15 or later. Hold a key, speak in any app, and clean text lands at the cursor, with per-app profiles and an optional review that stops before pasting only when a number, negation or name changed. Claude Code, Codex and scripts can use its \`glyvox\` command to transcribe files, create profiles and change settings. Speech and refinement run on the Mac or with services you choose, each chosen independently. Its Transcribe page records app audio and the microphone or imports audio and video files, then transcribes them with the on-device or cloud speech model you choose, with optional summaries, and with timestamps and speaker labels from on-device models or Soniox, for a meeting or any other recording.

${facts}

The linked pages contain current product facts and availability. A longer plain-text version, with the homepage questions answered, is at ${url("/llms-full.txt")}.

## Product

- [Glyvox](${url("/")}): Features and an illustrative dictation sample.
- [Support](${url("/support/")}): Permissions, setup, and troubleshooting.
- [Privacy](${url("/privacy/")}): ${pages.en.privacy.description}
- [Feedback](${url("/feedback/")}): Report a problem or suggest an idea privately, or on GitHub.
- [Changelog](${url("/changelog/")}): Product changes with original release links.

## Guides

- [Setup guides](${url("/guides/")}): ${pages.en.hub.description}

${guides.map((guide) => `- [${guide.title}](${url(guide.href)}): ${guide.description}`).join("\n")}

${translated}

## Source

- [Download](${siteLinks.download}): The signed DMG of the latest release, notarized by Apple.
- [Source repository](${siteLinks.source}): Implementation and license.
- [Build instructions](${siteLinks.build}): Build Glyvox from source.
`,
    { headers: { "Content-Type": "text/plain; charset=utf-8" } },
  );
};
