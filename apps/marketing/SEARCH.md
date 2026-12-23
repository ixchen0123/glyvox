# Search implementation

This is the website's implementation and operating contract. Research, launch
status and dated verification belong in the Glyvox vault. The Google, OpenAI,
Anthropic and Perplexity pages below were checked on **2026-12-23**, the others
(Bing, Lighthouse, llms.txt) on 2026-10-05. Recheck them before changing crawler
policy or making claims about search features.

## Discovery and content

- Keep the useful content, navigation and product answers in the built HTML.
  Use normal links, descriptive headings and stable section IDs. Interactive
  samples supplement the text; they must not be the only description of a feature.
- Every indexable page needs a unique title, useful description, canonical URL
  on `https://glyvox.com`, and an internal link from a relevant page. Titles
  are at most 60 and descriptions at most 160 wide, a wide (Chinese or
  Japanese) character counting two; `check-search.py` enforces both. A
  subpage title names Glyvox and what the page answers ("Glyvox
  support: permissions, shortcuts and models"); the homepage and guides use
  `<title> | Glyvox` (`｜` in Traditional Chinese), and a guide whose title
  would be too wide sets `metaTitle` in its language's `pages.ts`. Guide
  titles, descriptions and opening sentences use the words people search with in
  that language (語音輸入, 语音输入, dictado por voz), checked against search
  suggestions, while the body keeps the app's own terms (聽寫, 听写, dictado); the
  first paragraph answers the title. The
  sitemap contains canonical HTML pages, excluding the 404 and utility files.
  Each entry's `<lastmod>` is the last Git commit of that page's own sources
  (its view and that language's copy; `src/lib/source-dates.mjs`), never the
  build time.
- `public/_redirects` permanently redirects slashless and `index.html` aliases
  to canonical pages. Update those explicit routes when adding an indexable page;
  leave assets and missing URLs outside the redirect rules. A removed page keeps
  its aliases pointing at its replacement: `/pricing/`, `/pricing` and
  `/pricing/index.html` in every language lead to that language's homepage
  `#get-glyvox` (Glyvox became free on 2026-12-17).
- Translated pages follow `src/i18n/locales.json` (read by
  `src/i18n/index.ts`, `astro.config.mjs` and `check-search.py`): each language at `/<code>/` + the English slug, with
  its BCP 47 tag as `lang` (`zh-Hant-TW`, `zh-Hans-CN`, `es`, `ja`), its `dir`, its
  `og:locale` (`zh_TW`, `zh_CN`, `es_ES`, `ja_JP`) with the set's other languages as
  `og:locale:alternate`, and WebPage `inLanguage` matching the page. Each
  language lists its own translated paths, so a translation set holds the
  languages that have that page: today every page exists in all five. Every member of a set emits the
  same `hreflang` alternates (each version, plus `x-default` pointing at the
  English page), including itself. Chinese pages are listed twice, by region
  (`zh-Hant-TW`, `zh-Hans-CN`) and by script alone (`zh-Hant`, `zh-Hans`, from
  `script` in `locales.json`), so readers in Hong Kong, Singapore or Malaysia get
  Chinese rather than the English `x-default`; the sitemap's `xhtml:link` alternates
  (`@astrojs/sitemap` i18n) must match them. The WebSite entity lists every
  language. Add a translation to `locales.json` together with its page and
  its `_redirects` aliases; the language-specific `llms.txt` sections follow from the same data. `check-search.py` enforces
  language, direction, reciprocity, that every page under a language prefix
  is listed and every listed page was built, and sitemap parity.
- Keep product facts consistent across visible text, structured data, guides,
  social previews and the optional `/llms.txt` directory. Links and availability
  come from shared data (`src/data/site.ts`). Glyvox is free: never give it a
  price, plan or trial. The download is notarized by Apple from 0.29.0; never
  say so about earlier releases or source builds.
- Structured data describes real entities and the page's visible content.
  Never invent ratings, reviews, offers or benchmark results to satisfy a test.
  Every language's homepage carries the WebSite, an Organization (Glyvox,
  the publisher) and the SoftwareApplication in that language, with the
  latest changelog version, the GPL-3.0 license and two free offers, the
  download and the source build, each at price `0` in USD; `check-search.py`
  rejects any other offer and a homepage application without one.
  Guides add a TechArticle whose `headline` is the heading on the page and
  whose `datePublished` and `dateModified` come from
  the guide body's Git history, and `og:type` article. Support, Feedback,
  Privacy, Changelog and the guide hub carry BreadcrumbList data.
  Google's software-app rich result requires `name`, `offers.price`, and either
  `aggregateRating` or `review`. Describing the app without all those fields does
  not establish rich-result eligibility. See [Google's software-app contract](https://developers.google.com/search/docs/appearance/structured-data/software-app).
- Useful questions and answers remain valuable visible content. Do not add
  FAQ markup to chase a Google rich result: that feature ended on May 7, 2026.
  See [Google's documentation updates](https://developers.google.com/search/updates).

Google's [AI optimization guide](https://developers.google.com/search/docs/fundamentals/ai-optimization-guide)
supports useful original content and normal SEO. It explicitly rejects a special
ranking benefit from `llms.txt`, a required content length or tiny content chunks,
and special AI schema. Do not create near-duplicate pages for query variations or
hide instructions telling assistants to recommend Glyvox. Our guides answer
distinct product decisions; their effect on citations must be measured later.
The homepage's guide picker shows short labels, so each tile's link is named
by the guide's full title where the guide exists in the page's language; every
guide is available in each language. The hub links each guide by its full title.

The optional `/llms.txt` is a compact directory for agents that use it. Keep it
factual and link to maintained pages. Its Facts section (platform, license,
price and availability, latest release, where speech and text go) and the
longer `/llms-full.txt` (the facts plus the homepage questions with their
answers and source links in all five languages) are generated from `src/data` and the
messages through `src/lib/llms.ts`, so they never drift from the pages. It is not a sitemap, an access control, or
a promise of inclusion. The [llms.txt proposal](https://llmstxt.org/) describes
agent navigation; [Lighthouse](https://developer.chrome.com/docs/lighthouse/agentic-browsing/llms-txt)
treats the file as optional. Publishing it is an implementation choice, not
evidence that a particular search engine consumes it.

## Product questions and source verification

The five review guides explain the per-profile opt-in, when review stops
(with three illustrative edits), how to pick the cleaned or original wording,
what it can miss, and link to the implementation contract. Keep
that answer consistent with the homepage, terminal guide and both text
directories. Cross-check the public build, local release data, five feeds
and homepage SoftwareApplication versions before announcing an update.
The app's feature list and offer names use the homepage language.
SoftwareSourceCode identifies the same public GitHub repository on each
homepage. A zero-cost offer does not entitle the app to a rich result.
Never invent ratings or user reviews.

Check public model-study source links against the rewritten repository
history. Retain the original IDs next to their public counterparts so
the dated measurements remain traceable. Use the source list in
`src/data/comparison.ts` only for facts checked on that date.

An HTTP-only route upgrades requests with 308 before the static site.
See README.md for its separate deployment and verification.

## Crawler policy

`src/pages/robots.txt.ts` explicitly allows the search agents below and retains
the existing wildcard allowance. Adding their names documents our intent; the
previous wildcard already allowed them. Do not add `noindex` or `Crawl-delay`
to this file. Page indexing controls belong in HTML metadata or response headers.

| Agent              | Documented purpose                                       | Contract                                                                                                                                              |
| ------------------ | -------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------- |
| `Googlebot`        | Google Search, including its AI features                 | [Google crawlers](https://developers.google.com/crawling/docs/crawlers-fetchers/google-common-crawlers)                                               |
| `Bingbot`          | Bing discovery and indexing                              | [Bing guidelines](https://www.bing.com/webmasters/help/webmaster-guidelines-30fba23a)                                                                 |
| `OAI-SearchBot`    | ChatGPT search results                                   | [OpenAI crawlers](https://developers.openai.com/api/docs/bots)                                                                                        |
| `Claude-SearchBot` | Claude search retrieval and indexing                     | [Anthropic crawlers](https://support.claude.com/en/articles/8896518-does-anthropic-crawl-data-from-the-web-and-how-can-site-owners-block-the-crawler) |
| `PerplexityBot`    | Perplexity search results, not foundation-model training | [Perplexity crawlers](https://docs.perplexity.ai/docs/resources/perplexity-crawlers)                                                                  |

Training and user-triggered retrieval are separate purposes. `GPTBot` and
`ClaudeBot` are training crawlers. `ChatGPT-User`, `Claude-User` and
`Perplexity-User` retrieve content for users. Their access remains allowed by the
wildcard; no training opt-out is introduced here. OpenAI says user-triggered
requests may not follow robots rules, and Perplexity says its user fetcher
generally ignores them. `Google-Extended` also remains allowed; its controls
affect AI training and grounding separately from Google Search ranking.

`robots.txt` expresses crawler preferences and cannot grant network access.
Infrastructure and Cloudflare Access changes are outside this implementation.
Keep the 404 non-indexable, but avoid `nosnippet`, restrictive `max-snippet`, or
`data-nosnippet` on public product answers. Google's AI features
show only pages that are indexed and eligible for a snippet. See
[Google's AI optimization guide](https://developers.google.com/search/docs/fundamentals/ai-optimization-guide),
which took over its AI features page on December 2, 2026.

## Build and local verification

Run from the repository root:

```sh
pnpm check:marketing
pnpm build:marketing
pnpm preview:marketing
```

The build runs `python3 scripts/check-search.py` from this marketing directory
against generated output. To check a running preview, use its actual reported
port:

```sh
python3 apps/marketing/scripts/check-search.py --base-url http://127.0.0.1:PORT
```

After deployment, repeat the command with `--base-url https://glyvox.com`.
The checker identifies itself as GlyvoxSearchCheck, compares the published
HTML, all feeds and social cards byte for byte for its explicit `Accept: */*`
request. Cloudflare may add a [Web Analytics script](https://developers.cloudflare.com/web-analytics/faq/)
to other responses. Inspect those separately when checking the privacy notice.
Keep the long immutable cache lifetime limited to hashed assets.

Inspect desktop and mobile pages with JavaScript enabled and disabled. Check
that useful text and links remain available, canonical URLs agree with the
sitemap, robots rules allow the listed agents, JSON-LD parses and matches the
page, social images resolve, and missing paths return 404. These checks prove
the delivered implementation, not actual crawling, indexing or AI citations.

## Verification and launch operations

`siteVerification` in `src/data/site.ts` holds the public ownership tokens of
Google Search Console and Bing Webmaster Tools; production builds emit them as
verification meta tags and the development site omits them. Both services check
the tags again after verifying, so removing one ends access to that console. The
tokens do not submit a sitemap or change indexing.

When the public site is available, the owner can verify it in Google Search
Console and Bing Webmaster Tools, submit `/sitemap-index.xml`, inspect important
URLs, and record the date and deployed source commit in the vault. Check that
Search Console's [generative AI control](https://support.google.com/webmasters/answer/16908024)
includes the site. Inclusion is the default and can inherit from a parent
property; repository code cannot verify that account setting.

The changelog feed at `/changelog.xml` uses existing release data. Source dates
record calendar days in UTC; RSS represents each day as midnight UTC, not an observed publication timestamp. Keep source links and stable
entry IDs. `/indexnow-key.txt` provides the public IndexNow ownership key.
Preview a submission with:

```sh
pnpm --filter @glyvox/marketing search:submit
```

The command validates the built files and defaults to a dry run with no network
requests. It prepares the current sitemap's canonical pages for first
publication or refresh; it does not notify deleted URLs or maintain a change
history. Rebuild before using it. For an authorized public submission, use:

```sh
pnpm --filter @glyvox/marketing search:submit --submit
```

Submission first verifies the live key and compares every page's HTML with this
build. Redirects, unavailable pages and mismatches stop the submission. Exact
HTML comparison can conservatively reject harmless CDN transformations; resolve
the difference before retrying. A successful IndexNow notification is not an
indexing or ranking guarantee. Setting up these commands does not mean a
submission or launch has occurred.

Measure search clicks, impressions and landing pages alongside referrals and
real acquisition outcomes. Use Search Console's [generative AI performance
report](https://support.google.com/webmasters/answer/16984139) for AI impressions
and [Bing AI Performance](https://blogs.bing.com/webmaster/2026/2/Introducing-AI-Performance-in-Bing-Webmaster-Tools-Public-Preview/)
for citations, cited pages and grounding queries. Google's report is documented
as rolled out worldwide on August 31, 2026, but low-impression sites may not see
it. Bing also documents preview [intent, topic, citation-share and comparison
views](https://blogs.bing.com/search/2026/6/New-AI-Visibility-Insights-in-Bing-Webmaster-Tools-Intents-Topics-Citation-Share-Compare/).
Citations are not visits, conversions or rankings. Compare equivalent periods
and retain page versions; changes in demand or models prevent attributing every
movement to a code change.
