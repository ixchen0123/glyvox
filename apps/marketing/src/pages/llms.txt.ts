import type { APIRoute } from "astro";
import { guides, zhGuides } from "../data/guides";
import { siteLinks } from "../data/site";
import { languageName, locales, localizedPath, translatedPaths } from "../i18n";
import { messages } from "../i18n/messages";

// Optional navigation for tools that read llms.txt. HTML is authoritative;
// this file is not a ranking signal or a crawler permission mechanism.
export const GET: APIRoute = ({ site }) => {
  if (!site) throw new Error("The site directory requires Astro.site.");
  const url = (path: string) => new URL(path, site).href;
  // Each language's homepage and pricing page, in that language. The
  // Traditional Chinese guides follow their own section.
  const translated = locales
    .filter((locale) => locale !== "en" && locale !== "zh-tw")
    .map((locale) => {
      const home = messages[locale].home;
      const pricing = messages[locale].pricing;
      const lines = [
        `## ${languageName[locale]}`,
        "",
        `- [Glyvox](${url(localizedPath("/", locale))}): ${home.description}`,
      ];
      if (translatedPaths[locale].includes("/pricing/"))
        lines.push(
          `- [${pricing.heading}](${url(localizedPath("/pricing/", locale))}): ${pricing.description}`,
        );
      return lines.join("\n");
    })
    .join("\n\n");
  return new Response(
    `# Glyvox

> Glyvox is an open-source menu-bar dictation app for Apple silicon Macs running macOS 15 or later. It transcribes speech, optionally refines the text, and inserts it at the cursor. Speech and refinement providers are chosen independently. Its Meetings page records app audio and the microphone or imports audio and video files, then transcribes them with optional speaker labels.

The linked pages contain current product facts and availability. The source build is free. See Pricing for official-build availability and license terms.

## Product

- [Glyvox](${url("/")}): Features and an illustrative dictation sample.
- [Pricing and availability](${url("/pricing/")}): Source build, official licenses, and provider costs.
- [Support](${url("/support/")}): Permissions, setup, and troubleshooting.
- [Changelog](${url("/changelog/")}): Product changes with original release links.

## Guides

${guides.map((guide) => `- [${guide.title}](${url(guide.href)}): ${guide.description}`).join("\n")}

## Traditional Chinese (Taiwan)

- [Glyvox 首頁](${url("/zh-tw/")}): 中英混合聽寫、會議逐字稿與功能介紹。
- [價格](${url("/zh-tw/pricing/")}): 自行編譯、官方授權與服務商費用。
${zhGuides.map((guide) => `- [${guide.title}](${url(guide.href)}): ${guide.description}`).join("\n")}

${translated}

## Source

- [Source repository](${siteLinks.source}): Implementation and license.
- [Build instructions](${siteLinks.build}): Build Glyvox from source.
`,
    { headers: { "Content-Type": "text/plain; charset=utf-8" } },
  );
};
