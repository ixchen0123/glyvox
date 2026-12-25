import type { Locale } from "../i18n";

// Apple's own steps for recording a call, linked from Support in the reader's
// language (AD-379). Recheck both pages in every language before changing the date.
export const callRecordingChecked = "2026-12-25";

const apple: Record<Locale, string> = {
  en: "",
  "zh-tw": "/zh-tw",
  "zh-cn": "/zh-cn",
  es: "/es-es",
  ja: "/ja-jp",
};

export function callRecordingHelp(locale: Locale) {
  const guide = `https://support.apple.com${apple[locale]}/guide`;
  return {
    faceTime: `${guide}/facetime/fctmb53ce460/mac`,
    phone: `${guide}/phoneapp/phn4828a6/mac`,
  };
}
