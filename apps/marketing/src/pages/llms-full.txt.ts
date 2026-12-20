import type { APIRoute } from "astro";
import { siteLinks } from "../data/site";
import { productFacts, richText } from "../lib/llms";
import { messages } from "../i18n/messages";

// The long companion to /llms.txt: the product facts plus the homepage
// questions with their answers, as plain Markdown in English. The
// HTML pages stay authoritative.
export const GET: APIRoute = ({ site }) => {
  if (!site) throw new Error("The site directory requires Astro.site.");
  const copy = messages.en;
  const home = copy.home.faq;
  const questions = (list: [string, Parameters<typeof richText>[0]][]) =>
    list
      .map(
        ([question, answer]) =>
          `### ${question}\n\n${richText(answer, "en", site)}`,
      )
      .join("\n\n");
  return new Response(
    `# Glyvox

> ${copy.home.lede}

${productFacts()}

## Questions

${questions([home.review, home.profiles, home.free, home.macs, home.offline, home.data, home.apple])}

## Source

- [Download](${siteLinks.download})
- [Source repository](${siteLinks.source})
- [Build instructions](${siteLinks.build})
- [Releases](${siteLinks.releases})
`,
    { headers: { "Content-Type": "text/plain; charset=utf-8" } },
  );
};
