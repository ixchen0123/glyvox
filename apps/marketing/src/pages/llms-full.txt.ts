import type { APIRoute } from "astro";
import { languageName, locales, localizedPath } from "../i18n";
import { siteLinks } from "../data/site";
import { productFacts, richText } from "../lib/llms";
import { messages } from "../i18n/messages";

// The long companion to /llms.txt: the product facts plus the homepage
// questions with their answers, as localized Markdown. The
// HTML pages stay authoritative.
export const GET: APIRoute = ({ site }) => {
  if (!site) throw new Error("The site directory requires Astro.site.");
  const copy = messages.en;
  const questions = locales
    .map((locale) => {
      const home = messages[locale].home;
      const source = new URL(localizedPath("/", locale) + "#questions", site);
      return [
        `## [${home.faqTitle} · ${languageName[locale]}](${source.href})`,
        ...Object.values(home.faq).map(
          ([question, answer]) =>
            `### ${question}\n\n${richText(answer, locale, site)}`,
        ),
      ].join("\n\n");
    })
    .join("\n\n");
  return new Response(
    `# Glyvox

> ${copy.home.lede[0]}

${productFacts()}

${questions}

## Source

- [Download](${siteLinks.download})
- [Source repository](${siteLinks.source})
- [Build instructions](${siteLinks.build})
- [Releases](${siteLinks.releases})
`,
    { headers: { "Content-Type": "text/plain; charset=utf-8" } },
  );
};
