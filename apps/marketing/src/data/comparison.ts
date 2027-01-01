// Every cell of the comparison names the sources it comes from by id; a cell
// without one says it was not checked. Recheck a source before changing its date
// or the localized rows. `checked` is the UTC day on which every source without
// a date of its own was opened and compared with its cells. A source that was
// not opened then keeps its earlier day in its own `checked`, and the guide's
// opening sentence, in every language, must not give one day for all of them.
const checked = "2027-01-01";
const glyvoxDocs =
  "https://github.com/ixchen0123/glyvox/blob/v0.38.15-build.1794";

const entries = {
  glyvox: { label: "Glyvox", url: `${glyvoxDocs}/README.md` },
  glyvoxReview: {
    label: "Glyvox · Review and profiles",
    url: `${glyvoxDocs}/docs/automation.md`,
  },
  glyvoxImport: {
    label: "Glyvox · Import",
    url: `${glyvoxDocs}/docs/media-transcription.md`,
  },
  glyvoxCommand: {
    label: "Glyvox · Command line",
    url: `${glyvoxDocs}/docs/cli.md`,
  },
  handy: { label: "Handy", url: "https://github.com/cjpais/Handy" },
  fluidVoice: {
    label: "FluidVoice · GitHub",
    url: "https://github.com/altic-dev/FluidVoice",
  },
  fluidVoiceSite: { label: "FluidVoice", url: "https://fluidvoice.com/" },
  openWhispr: {
    label: "OpenWhispr · GitHub",
    url: "https://github.com/OpenWhispr/openwhispr",
  },
  openWhisprPricing: {
    label: "OpenWhispr · Pricing",
    url: "https://openwhispr.com/pricing",
  },
  openWhisprIos: {
    label: "OpenWhispr · iOS",
    url: "https://docs.openwhispr.com/platform/mobile",
  },
  openWhisprAndroid: {
    label: "OpenWhispr · Android",
    url: "https://docs.openwhispr.com/platform/android",
  },
  voiceInk: {
    label: "VoiceInk · Pricing",
    url: "https://tryvoiceink.com/pricing",
  },
  voiceInkModels: {
    label: "VoiceInk · Introduction",
    url: "https://tryvoiceink.com/docs/introduction",
  },
  voiceInkFiles: {
    label: "VoiceInk · Transcription",
    url: "https://tryvoiceink.com/docs/transcribe-audio-files",
  },
  voiceInkModes: {
    label: "VoiceInk · Modes",
    url: "https://tryvoiceink.com/docs/mode-settings",
  },
  superwhisper: { label: "Superwhisper", url: "https://superwhisper.com/" },
  superwhisperPlans: {
    label: "Superwhisper · Plans",
    url: "https://superwhisper.com/docs/billing/plans",
  },
  superwhisperFiles: {
    label: "Superwhisper · File transcription",
    url: "https://superwhisper.com/docs/get-started/transcribe-files",
  },
  superwhisperIos: {
    label: "Superwhisper · iOS",
    url: "https://superwhisper.com/docs/get-started/ios",
  },
  superwhisperAgents: {
    label: "Superwhisper · Coding agents",
    url: "https://superwhisper.com/docs/get-started/coding-agents",
  },
  macWhisper: { label: "MacWhisper", url: "https://www.macwhisper.com/" },
  macWhisperIos: {
    label: "MacWhisper · iOS",
    url: "https://docs.macwhisper.com/article/33-macwhisper-for-ios",
  },
  macWhisperCommand: {
    label: "MacWhisper · Command line",
    url: "https://docs.macwhisper.com/article/57-macwhisper-command-line-tool",
  },
  wisprFlow: {
    label: "Wispr Flow · Pricing",
    url: "https://wisprflow.ai/pricing",
  },
  wisprFlowPrivacy: {
    label: "Wispr Flow · Privacy",
    url: "https://wisprflow.ai/privacy",
  },
  wisprFlowFiles: {
    label: "Wispr Flow · Audio files",
    url: "https://docs.wisprflow.ai/articles/7689167034-can-i-upload-audio-files-to-wispr-flow-for-transcription",
  },
  typeless: { label: "Typeless", url: "https://www.typeless.com/" },
  typelessPricing: {
    label: "Typeless · Pricing",
    url: "https://www.typeless.com/pricing",
  },
  typelessData: {
    label: "Typeless · Data controls",
    url: "https://www.typeless.com/data-controls",
  },
  apple: {
    label: "Apple",
    url: "https://support.apple.com/guide/mac-help/dictate-messages-and-documents-mh40584/mac",
  },
  appleIphone: {
    label: "Apple · iPhone",
    url: "https://support.apple.com/guide/iphone/dictate-text-iph2c0651d2/ios",
  },
} satisfies Record<string, { label: string; url: string; checked?: string }>;

export type SourceId = keyof typeof entries;

/** The numbered list at the end of the page; a cell's number points here. */
export const sources = (Object.keys(entries) as SourceId[]).map(
  (id, index) => ({ id, number: index + 1, checked, ...entries[id] }),
);

export const sourceOf = (id: SourceId) =>
  sources.find((source) => source.id === id)!;

/** What a cell says, then the pages it comes from. */
export type Cell = [text: string, ...from: SourceId[]];
/** One table: products that a reader would weigh against each other. */
export interface Group {
  title: string;
  rows: { name: string; cells: Cell[] }[];
}

/** Claude Code's own dictation, compared in the coding-agent guide. It has a
 * date of its own: the day its page was last compared with that guide. */
export const claudeVoice = {
  url: "https://code.claude.com/docs/en/voice-dictation",
  checked: "2027-01-01",
};
