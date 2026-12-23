import type { Locale } from "../i18n";

// The official pages behind the guide to a Mac's own Dictation not working.
// Every step on that page links the one it comes from, in the reader's
// language. Recheck them all before changing the date: Apple's guides for the
// macOS versions the guide names, Google's help pages, and the terminals'
// release notes and Warp's issue, which was still open on that day.
export const dictationHelpChecked = "2026-12-23";

const apple: Record<Locale, string> = {
  en: "",
  "zh-tw": "/zh-tw",
  "zh-cn": "/zh-cn",
  es: "/es-es",
  ja: "/ja-jp",
};
// Apple's Spanish site has no feature availability page.
const languages: Record<Locale, string> = {
  en: "www.apple.com",
  "zh-tw": "www.apple.com/tw",
  "zh-cn": "www.apple.com.cn",
  es: "www.apple.com",
  ja: "www.apple.com/jp",
};
const google: Record<Locale, string> = {
  en: "en",
  "zh-tw": "zh-TW",
  "zh-cn": "zh-CN",
  es: "es",
  ja: "ja",
};

export function dictationHelp(locale: Locale) {
  const mac = (topic: string) =>
    `https://support.apple.com${apple[locale]}/guide/mac-help/${topic}/mac`;
  return {
    troubleshoot: mac("mchlc480652b"),
    dictate: mac("mh40584"),
    keyboard: mac("kbdm162"),
    voiceControl: mac("mh40719"),
    screenTime: mac("mchl3a19a9e7"),
    soundInput: mac("mchlp2567"),
    microphoneAccess: mac("mchla1b1e1fe"),
    languages: `https://${languages[locale]}/macos/feature-availability/#dictation`,
    docs: `https://support.google.com/docs/answer/4492226?hl=${google[locale]}`,
    chrome: `https://support.google.com/chrome/answer/2693767?hl=${google[locale]}`,
    ghostty: "https://ghostty.org/docs/install/release-notes/1-4-0",
    kitty: "https://sw.kovidgoyal.net/kitty/changelog/",
    iterm: "https://iterm2.com/downloads.html",
    warpIssue: "https://github.com/warpdotdev/warp/issues/884",
    warpVoice:
      "https://docs.warp.dev/agents/local-agents/interacting-with-agents/voice/",
  };
}
