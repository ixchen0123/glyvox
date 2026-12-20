import { license, siteLinks } from "../data/site";
import { languageTag, locales, type Locale } from "../i18n";

export interface Breadcrumb {
  name: string;
  path: string;
}

export const siteName = "Glyvox";
export const defaultTitle =
  "Glyvox | Free open-source Mac dictation with review";
export const defaultDescription =
  "Dictate on your Mac, choose a writing style for each app and review flagged changes before pasting. Free and open source, with local or cloud models.";
/** Each language's sharing image (scripts/render-social-card.swift). */
export const socialImagePath = (locale: Locale) =>
  locale === "en" ? "/social-card.png" : `/social-card-${locale}.png`;
/** The social card's text, described in each page's language. */
export const socialImageAlt: Record<Locale, string> = {
  en: "Glyvox · Dictate on Mac. Check flagged edits. Paste when ready. Free and open source · Local or cloud models",
  "zh-tw":
    "Glyvox · 用聲音寫進每個 App。 有疑慮的改動， 貼上前先確認。 免費開源 · 本機或雲端模型",
  "zh-cn":
    "Glyvox · 用语音写进每个 App。 有疑问的改动， 粘贴前先确认。 免费开源 · 本地或云端模型",
  es: "Glyvox · Dicta en tu Mac. Revisa los cambios. Pega cuando quieras. Gratis y de código abierto · En tu Mac o en la nube",
  ja: "Glyvox · Mac で音声入力。 気になる変更は ペースト前に確認。 無料・オープンソース · ローカルまたはクラウド",
};

/** HTML routes use the same trailing slash as Astro's directory output. */
export function canonicalURL(path: string, site: URL): URL {
  if (!path.startsWith("/") || path.startsWith("//")) {
    throw new Error("Canonical paths must be absolute paths on this site.");
  }
  const canonical = new URL(path, site);
  if (canonical.origin !== site.origin) {
    throw new Error("Canonical paths must stay on this site.");
  }
  canonical.search = "";
  canonical.hash = "";
  canonical.pathname = `${canonical.pathname.replace(/\/+$/, "")}/`;
  return canonical;
}

/** Escape the HTML script boundary even when future copy contains markup. */
export function serializeStructuredData(value: unknown): string {
  return JSON.stringify(value).replace(/</g, "\\u003c");
}

/** A guide's dates (ISO 8601), from Git (src/lib/source-dates.mjs). */
export interface ArticleDates {
  published?: string;
  modified?: string;
}

export function pageStructuredData({
  canonical,
  title,
  description,
  breadcrumbs = [],
  locale = "en",
  home: isHome = false,
  version,
  article,
}: {
  canonical: URL;
  title: string;
  description: string;
  breadcrumbs?: Breadcrumb[];
  locale?: Locale;
  /** A homepage in any language: names the site and the app. */
  home?: boolean;
  /** The latest published app version (src/data/changelog.ts). */
  version?: string;
  article?: ArticleDates;
}) {
  const home = new URL("/", canonical);
  const websiteID = new URL("#website", home).href;
  const applicationID = new URL("#application", home).href;
  const publisherID = new URL("#publisher", home).href;
  const breadcrumbID = new URL("#breadcrumbs", canonical).href;
  const pageID = new URL("#webpage", canonical).href;
  const graph: Record<string, unknown>[] = [];

  if (isHome) {
    graph.push(
      {
        "@type": "WebSite",
        "@id": websiteID,
        name: siteName,
        url: home.href,
        inLanguage: locales.map((entry) => languageTag[entry]),
        publisher: { "@id": publisherID },
      },
      {
        "@type": "Organization",
        "@id": publisherID,
        name: siteName,
        url: home.href,
        logo: new URL("/glyvox-icon.png", home).href,
        sameAs: [siteLinks.source],
      },
      {
        "@type": "SoftwareSourceCode",
        "@id": new URL("#source", home).href,
        name: siteName,
        url: siteLinks.source,
        codeRepository: siteLinks.source,
        license: license?.url,
        programmingLanguage: "Swift",
        targetProduct: { "@id": applicationID },
      },
      {
        "@type": "SoftwareApplication",
        "@id": applicationID,
        name: siteName,
        url: canonical.href,
        description,
        inLanguage: languageTag[locale],
        image: new URL("/glyvox-icon.png", home).href,
        downloadUrl: siteLinks.download,
        softwareHelp: new URL("support/", canonical).href,

        releaseNotes: new URL("changelog/", canonical).href,
        applicationCategory: "UtilitiesApplication",
        operatingSystem: "macOS 15 or later",
        processorRequirements: "Apple silicon",
        ...(version && { softwareVersion: version }),
        license: license?.url,
        isAccessibleForFree: true,
        publisher: { "@id": publisherID },
        sameAs: [siteLinks.source],
        // Glyvox is free: the signed download and the source build are
        // both offered at no cost (check-search.py requires price 0, USD).
        offers: [
          {
            "@type": "Offer",
            name: "Download",
            price: "0",
            priceCurrency: "USD",
            url: siteLinks.download,
            availability: "https://schema.org/InStock",
          },
          {
            "@type": "Offer",
            name: "Source build",
            price: "0",
            priceCurrency: "USD",
            url: siteLinks.build,
            availability: "https://schema.org/InStock",
          },
        ],
        featureList: [
          "Dictation with text insertion at the cursor",
          "Independent local or cloud speech recognition and refinement",
          "Optional review before pasting with transcript comparison, replay when available, editing and draft retention",
          "Per-app writing profiles and vocabulary corrections",
          "Local, searchable dictation history",
          "Audio recording from apps and the microphone, and audio or video file transcription with optional speaker labels and summaries",
          "Dictation in many languages, with English and technical terms mixed in, using the selected speech model",
          "Traditional or Simplified Chinese output, including mixed Chinese and English speech with supported models",
        ],
      },
    );
  }

  graph.push({
    "@type": "WebPage",
    "@id": pageID,
    url: canonical.href,
    name: title,
    description,
    inLanguage: languageTag[locale],
    isPartOf: { "@id": websiteID },
    about: { "@id": applicationID },
    ...(isHome && { mainEntity: { "@id": applicationID } }),
    ...(breadcrumbs.length > 1 && {
      breadcrumb: { "@id": breadcrumbID },
    }),
    ...(article?.modified && { dateModified: article.modified }),
  });

  if (article) {
    graph.push({
      "@type": "TechArticle",
      "@id": new URL("#article", canonical).href,
      headline: title,
      description,
      inLanguage: languageTag[locale],
      mainEntityOfPage: { "@id": pageID },
      about: { "@id": applicationID },
      author: {
        "@type": "Organization",
        "@id": publisherID,
        name: siteName,
        url: home.href,
      },
      publisher: { "@id": publisherID },
      image: new URL(socialImagePath(locale), home).href,
      url: canonical.href,
      ...(article.published && { datePublished: article.published }),
      ...(article.modified && { dateModified: article.modified }),
    });
  }

  if (breadcrumbs.length > 1) {
    graph.push({
      "@type": "BreadcrumbList",
      "@id": breadcrumbID,
      itemListElement: breadcrumbs.map((entry, index) => ({
        "@type": "ListItem",
        position: index + 1,
        name: entry.name,
        item: canonicalURL(entry.path, home).href,
      })),
    });
  }

  return { "@context": "https://schema.org", "@graph": graph };
}
