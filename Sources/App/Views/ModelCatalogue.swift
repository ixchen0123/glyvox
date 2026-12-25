import GlyvoxCore
import AppKit
import SwiftUI

/// One downloadable or built-in speech model.
/// Everything else (installed, loaded, download, delete) derives from `select`.
struct ModelEntry: Identifiable, Sendable {
    enum Storage: Sendable { case download(sizeLabel: String), builtIn }
    let id: String
    let title: String
    let vendor: String
    let provider: String
    let brand: ModelBrand
    /// Runtime tags such as Core ML or a GGUF quantization. Languages come from
    /// `SpeechLanguagePolicy` through `languages`.
    let tags: [String]
    let speed: Int      // 1...5 relative rating; 0 means unrated
    let accuracy: Int   // 1...5 relative rating; 0 means unrated
    let storage: Storage
    let note: String
    /// Kept only for existing installs: listed while it is in use (default,
    /// profile binding, installed or downloading), never offered otherwise.
    let retired: Bool
    /// Points a speech config at this model.
    let select: @Sendable (inout ASRConfig) -> Void

    /// The title comes from Core's `ASRConfig.modelDisplayName`, the name Home,
    /// Profiles and the menu show, so the Models table cannot drift from it.
    init(id: String, vendor: String, provider: String, brand: ModelBrand, tags: [String], speed: Int, accuracy: Int,
         storage: Storage, note: String, retired: Bool = false, select: @escaping @Sendable (inout ASRConfig) -> Void) {
        var config = ASRConfig()
        select(&config)
        self.id = id
        self.title = config.modelDisplayName
        self.vendor = vendor
        self.provider = provider
        self.brand = brand
        self.tags = tags
        self.speed = speed
        self.accuracy = accuracy
        self.storage = storage
        self.note = note
        self.retired = retired
        self.select = select
    }

    func config(from base: ASRConfig) -> ASRConfig {
        var config = base
        select(&config)
        return config
    }

    func isSelected(_ current: ASRConfig) -> Bool {
        let mine = config(from: current)
        guard mine.kind == current.kind else { return false }
        return mine.engineID == current.engineID
    }

    var isDownloadable: Bool { if case .download = storage { return true } else { return false } }

    /// AD-071: whether Glyvox has evidence that this entry downloads, loads and
    /// transcribes. Built-in Apple Speech is provided by macOS and has no tier.
    var tier: ModelTier? {
        guard isDownloadable else { return nil }
        return ModelCatalogue.verificationEvidence[id] == nil ? .experimental : .verified
    }

    /// The visible strength of an entry outside the recommended set.
    var highlight: String? {
        id == LocalSpeechRecommendation.Model.qwen3Large.catalogueID && ModelCatalogue.speaksChinese
            ? String(localized: "Best for mixed Chinese and English") : nil
    }

    /// Supported languages with full names, the user's language first; nil when
    /// macOS owns them (Apple Speech). Cached, since names are formatted per code.
    @MainActor var languages: SpeechLanguageList? {
        if let cached = ModelCatalogue.languageCache[id] { return cached }
        let list = SpeechLanguageList.supported(by: config(from: ASRConfig()), preferredLanguage: ModelCatalogue.systemLanguage)
        ModelCatalogue.languageCache[id] = .some(list)
        return list
    }

    /// The row's language tag and tooltip (AD-122) and its info sheet's list (AD-145).
    @MainActor var languageInfo: ModelLanguageInfo {
        ModelLanguageInfo.make(id: id, title: title, config: config(from: ASRConfig()))
    }
}

extension LocalModelShortlist.Role {
    /// The one visible label a recommended-set row shows.
    func label(for reason: LocalSpeechRecommendation.Reason) -> (symbol: String, text: String) {
        switch self {
        case .recommended:
            switch reason {
            case .mixedChineseEnglish: ("star.fill", String(localized: "Best for mixed Chinese and English"))
            case .limitedMemory: ("star.fill", String(localized: "Best fit for this Mac's memory"))
            case .systemLanguage: ("star.fill", String(localized: "Best fit for your language"))
            }
        case .faster: ("hare", String(localized: "Smaller and faster"))
        case .smaller: ("arrow.down.forward.and.arrow.up.backward", String(localized: "Smaller download"))
        case .fullSize: ("scope", String(localized: "Full-size model, larger download"))
        case .singleLanguage: ("text.bubble", String(localized: "Built for one language"))
        case .mixedChineseEnglish: ("character.bubble", String(localized: "Best for mixed Chinese and English"))
        case .mandarin: ("scope", String(localized: "Best Mandarin accuracy, 20+ dialects"))
        case .multilingual: ("globe", String(localized: "More languages, larger download"))
        case .moreAccurate: ("scope", String(localized: "More accurate, uses more memory"))
        case .lessMemory: ("memorychip", String(localized: "Uses less memory"))
        }
    }
}

enum ModelTier: Equatable {
    case verified, experimental

    var title: String {
        switch self {
        case .verified: String(localized: "ModelTierVerified", defaultValue: "Verified",
                               comment: "Tag on one model's row: this model is verified")
        case .experimental: String(localized: "Experimental")
        }
    }

    var symbol: String {
        switch self {
        case .verified: "checkmark.seal"
        case .experimental: "flask"
        }
    }

    var detail: String {
        switch self {
        case .verified: String(localized: "Downloaded, loaded and used to transcribe in Glyvox's own tests.")
        case .experimental: String(localized: "Not yet tested end to end in Glyvox. It may fail to load or transcribe poorly.")
        }
    }
}

enum ModelCatalogue {
    /// Pinned bytes, so the label matches what the download actually fetches.
    private static func qwenSize(_ model: String) -> String { PinnedHubModelCatalog.qwen3(model)?.sizeLabel ?? "" }

    static let entries: [ModelEntry] = [
        ModelEntry(
            id: "qwen3:1.7b", vendor: "Alibaba · MLX", provider: "Alibaba", brand: .qwen,
            tags: [], speed: 4, accuracy: 5, storage: .download(sizeLabel: qwenSize("aufklarer/Qwen3-ASR-1.7B-MLX-5bit")),
            // Measured for mixed Chinese and English (eval/mixed-asr); other users
            // see its reach instead of a claim about a language they do not speak.
            note: speaksChinese ? String(localized: "Best for mixed Chinese and English.") : String(localized: "Recognizes 30 languages.")
        ) { $0.kind = .qwen3; $0.qwen3Model = "aufklarer/Qwen3-ASR-1.7B-MLX-5bit" },
        ModelEntry(
            id: "qwen3:0.6b", vendor: "Alibaba · MLX", provider: "Alibaba", brand: .qwen,
            tags: [], speed: 5, accuracy: 3, storage: .download(sizeLabel: qwenSize("aufklarer/Qwen3-ASR-0.6B-MLX-4bit")),
            note: String(localized: "Low memory, very fast.")
        ) { $0.kind = .qwen3; $0.qwen3Model = "aufklarer/Qwen3-ASR-0.6B-MLX-4bit" },
        ModelEntry(
            id: "sherpa:fireRed", vendor: "FireRed · ONNX", provider: "FireRed", brand: .fireRed,
            tags: [], speed: 3, accuracy: 5, storage: .download(sizeLabel: SherpaTranscriber.Model.fireRed.sizeLabel),
            note: String(localized: "Best Mandarin accuracy, 20+ dialects.")
        ) { $0.kind = .fireRed },
        ModelEntry(
            id: "cohere", vendor: "Cohere · MLX", provider: "Cohere", brand: .cohere,
            tags: [], speed: 4, accuracy: 5, storage: .download(sizeLabel: PinnedHubArtifact.cohere("aufklarer/Cohere-Transcribe-2B-MLX-5bit")?.sizeLabel ?? ""),
            note: String(localized: "Best open English model.")
        ) { $0.kind = .cohere; $0.cohereModel = "aufklarer/Cohere-Transcribe-2B-MLX-5bit" },
        ModelEntry(
            id: "sherpa:senseVoiceMultilingual", vendor: "FunAudioLLM · ONNX", provider: "Alibaba", brand: .alibaba,
            tags: [], speed: 5, accuracy: 3, storage: .download(sizeLabel: SherpaTranscriber.Model.senseVoiceMultilingual.sizeLabel),
            note: String(localized: "Small and fast. Weaker with English terms in Chinese speech.")
        ) { $0.kind = .senseVoiceMultilingual },
        // Through 0.11.0 this Cantonese fine-tune (WSYue, sherpa-onnx 2025-09-09)
        // was the only SenseVoice; its ID keeps existing selections exact. The
        // AD-083 follow-up found it no clearer for Cantonese than the original
        // (FLEURS CER 8.7% against 9.5%) and worse elsewhere, so it is retired.
        ModelEntry(
            id: "sherpa:senseVoice", vendor: "ASLP-lab · ONNX", provider: "Alibaba", brand: .alibaba,
            tags: [], speed: 5, accuracy: 3, storage: .download(sizeLabel: SherpaTranscriber.Model.senseVoice.sizeLabel),
            note: String(localized: "Cantonese fine-tune of SenseVoice. Weak with English; no Japanese or Korean."),
            retired: true
        ) { $0.kind = .senseVoice },
        ModelEntry(
            id: "sherpa:parakeet", vendor: "NVIDIA · ONNX", provider: "NVIDIA", brand: .nvidia,
            tags: [], speed: 0, accuracy: 0, storage: .download(sizeLabel: SherpaTranscriber.Model.parakeet.sizeLabel),
            note: String(localized: "25 European languages.")
        ) { $0.kind = .parakeet },
        ModelEntry(
            id: "apple", vendor: "macOS 26 · Neural Engine", provider: "Apple", brand: .apple,
            tags: [], speed: 5, accuracy: 3, storage: .builtIn,
            note: String(localized: "macOS manages language assets.")
        ) { $0.kind = .apple },
    ] + WhisperModelVariant.allCases.map { variant in
        ModelEntry(id: variant == .turbo ? "whisper:turbo" : "whisper:\(variant.rawValue)", vendor: variant.isEnglishOnly ? "Hugging Face · Core ML" : "OpenAI · Core ML",
                   provider: variant.isEnglishOnly ? "Hugging Face" : "OpenAI", brand: variant.isEnglishOnly ? .huggingFace : .openAI,
                   tags: ["Core ML"], speed: variant == .turbo ? 3 : 0,
                   accuracy: variant == .turbo ? 3 : 0, storage: .download(sizeLabel: variant.sizeLabel),
                   note: variant.note) { $0.kind = .whisperKit; $0.whisperModel = variant.rawValue }
    } + [
        ModelEntry(id: "sherpa:orukeet", vendor: "Oruk · ONNX", provider: "Oruk", brand: .oruk,
                   tags: ["ONNX"], speed: 0, accuracy: 0, storage: .download(sizeLabel: SherpaTranscriber.Model.orukeet.sizeLabel),
                   note: String(localized: "25 European languages.")) { $0.kind = .orukeet },
        ModelEntry(id: "sherpa:haasJa", vendor: "Third Intelligence · ONNX", provider: "Third Intelligence", brand: .thirdIntelligence,
                   tags: ["ONNX"], speed: 0, accuracy: 0, storage: .download(sizeLabel: SherpaTranscriber.Model.haasJa.sizeLabel),
                   note: SpeechLanguagePolicy.capabilities(for: ASRConfig(kind: .haasJa)).summary) { $0.kind = .haasJa }
    ] + CoreMLSpeechModelCatalog.models.map { model in
        // AD-083 (eval/eja-asr): Parakeet TDT v2 matched Qwen3-ASR 1.7B on English at a tenth of its latency.
        let rated = model.id == "parakeet-v2"
        return ModelEntry(id: "coreml:\(model.id)", vendor: "\(model.creator) · Core ML", provider: model.creator,
                   brand: model.creator == "Moondream" ? .moondream : model.creator == "Fermion Research" ? .fermion : .nvidia,
                   tags: ["Core ML"], speed: rated ? 5 : 0, accuracy: rated ? 5 : 0,
                   storage: .download(sizeLabel: model.sizeLabel), note: model.languageCapabilities.summary) {
            $0.kind = .fluidAudio; $0.model = model.id
        }
    } + GGUFModelCatalog.models.map { model in
        ModelEntry(id: "gguf:\(model.id)", vendor: "\(model.creator) · GGUF \(model.quantization)", provider: model.creator,
                          brand: ModelBrand(rawValue: model.brand)!, tags: ["GGUF \(model.quantization)"],
                          speed: 0, accuracy: 0, storage: .download(sizeLabel: model.sizeLabel),
                          note: model.languageCapabilities.summary) { $0.kind = .transcribeCpp; $0.model = model.id }
    }
}

extension ModelCatalogue {
    /// Local entries with recorded download, load and transcription evidence
    /// (AD-071). Keep the source beside each ID; every other download is
    /// Experimental until it gains the same evidence.
    static let verificationEvidence: [String: String] = {
        let coverage = "Vault Records/Verification/2026-10-12 Local Speech Model Coverage"
        let mixed = "eval/mixed-asr (2026-10-21, source 9620c26)"
        let fleurs = "eval/eja-asr (2026-10-24, source 04b048a)"
        var evidence = Dictionary(uniqueKeysWithValues: [
            "coreml:parakeet-v2", "coreml:parakeet-v3", "coreml:parakeet-v3-int4", "coreml:parakeet-ultra",
            "coreml:parakeet-redux", "coreml:phonon-2", "coreml:parakeet-110m", "coreml:parakeet-ja",
            "gguf:whisper-tiny", "gguf:moonshine-tiny", "gguf:moonshine-tiny-zh", "gguf:breeze-asr-25",
            "gguf:canary-180m-flash", "gguf:fun-asr-nano-2512", "gguf:gigaam-v3-ctc",
            "sherpa:orukeet", "sherpa:haasJa", "whisper:large-v3", "whisper:distil-large-v3_594MB",
        ].map { ($0, coverage) })
        // 2026-12-16 model refresh: downloaded, loaded and transcribed through the app.
        for id in ["gguf:cohere-transcribe-2.0", "gguf:cohere-transcribe-2.0-nano", "gguf:gigaam-v4-e2e-rnnt",
                   "gguf:gigaam-multilingual-v2-e2e-rnnt", "gguf:granite-speech-5.0-470m-turboctc",
                   "gguf:nemotron-labs-unified-asr-0.6b", "sherpa:haasJa"] {
            evidence[id] = "AD-170 local verification (2026-12-16)"
        }
        for id in ["qwen3:1.7b", "qwen3:0.6b", "sherpa:senseVoice", "sherpa:fireRed", "whisper:turbo"] {
            evidence[id] = mixed
        }
        // Downloaded through the app, loaded and measured on English, Japanese and Korean.
        for id in ["coreml:parakeet-v2", "coreml:parakeet-ja", "whisper:large-v3"] {
            evidence[id] = fleurs
        }
        // Installed through the app's pinned download, loaded and measured on
        // FLEURS en/ja/ko/yue/cmn and ASCEND (AD-083 follow-up).
        evidence["sherpa:senseVoiceMultilingual"] = "eval/eja-asr and eval/mixed-asr follow-up (2026-10-24, base 967e2ed)"
        // Downloaded through the app, loaded and measured on FLEURS Russian (AD-098).
        evidence["gguf:gigaam-v3-e2e-rnnt"] = "eval/intl-asr (2026-10-25, source 598bc7a)"
        return evidence
    }()

    /// The shortlist first, then the rest of the verified and built-in entries,
    /// then Experimental ones, each in catalogue order.
    static func grouped(_ entries: [ModelEntry], shortlist: LocalModelShortlist)
        -> (recommended: [(ModelEntry, LocalModelShortlist.Role)], verified: [ModelEntry], experimental: [ModelEntry]) {
        let recommended = shortlist.picks.compactMap { pick in entries.first { $0.id == pick.id }.map { ($0, pick.role) } }
        let order = Set(shortlist.ids)
        let rest = entries.filter { !order.contains($0.id) }
        return (recommended, rest.filter { $0.tier != .experimental }, rest.filter { $0.tier == .experimental })
    }

    /// AD-071. By default (`showsAll` off, not searching) Models lists only the
    /// compact recommended set, then "Your models": the entries in `inUse` (app
    /// default, profile binding, installed or downloading) that the set does not
    /// show. Showing all models, or searching, lists Recommended, then Verified
    /// (with built-in) rows, then the Experimental disclosure. Collapsed, that
    /// group still lists the Experimental entries in `inUse`, so a model the user
    /// relies on never disappears. Expanded or searching, it lists every
    /// Experimental entry in catalogue order.
    ///
    /// AD-124: outside search, `pinned` entries come first under Pinned, in
    /// catalogue order, and are left out of the groups below, so each row is
    /// listed once. A pinned shortlist entry keeps its recommendation label, and
    /// pinned retired or Experimental entries stay listed like ones in use.
    /// Searching keeps the normal order; rows still show their pin.
    static func localItems(_ entries: [ModelEntry], shortlist: LocalModelShortlist, inUse: Set<String>,
                           pinned: Set<String> = [], showsAll: Bool, expanded: Bool, searching: Bool) -> [LocalModelItem] {
        let entries = offered(entries, inUse: inUse.union(pinned))
        let groups = grouped(entries, shortlist: shortlist)
        let pinnedEntries = searching ? [] : entries.filter { pinned.contains($0.id) }
        let first = Set(pinnedEntries.map(\.id))
        var items: [LocalModelItem] = []
        for (index, entry) in pinnedEntries.enumerated() {
            let role = groups.recommended.first { $0.0.id == entry.id }?.1
            items.append(.model(entry, header: index == 0 ? .pinned : nil, role: role))
        }
        let recommendedHeader: LocalModelItem.Header = shortlist.recommendation.reason == .limitedMemory ? .recommendedForMemory : .recommended
        let recommended = groups.recommended.filter { !first.contains($0.0.id) }
        for (index, (entry, role)) in recommended.enumerated() {
            items.append(.model(entry, header: index == 0 ? recommendedHeader : nil, role: role))
        }
        guard showsAll || searching else {
            let yours = shortlist.inUse(catalogueOrder: entries.map(\.id), inUse: inUse).filter { !first.contains($0) }
            for (index, id) in yours.enumerated() {
                guard let entry = entries.first(where: { $0.id == id }) else { continue }
                items.append(.model(entry, header: index == 0 ? .yourModels : nil, role: nil))
            }
            return items
        }
        let verified = groups.verified.filter { !first.contains($0.id) }
        let experimental = groups.experimental.filter { !first.contains($0.id) }
        for (index, entry) in verified.enumerated() {
            let labelled = !items.isEmpty || !experimental.isEmpty
            items.append(.model(entry, header: index == 0 && labelled ? .verified : nil, role: nil))
        }
        if !experimental.isEmpty {
            let kept = experimental.filter { inUse.contains($0.id) }
            let open = expanded || searching
            items.append(.experimental(count: experimental.count, kept: open ? 0 : kept.count,
                                       expanded: open, searching: searching))
            items += (open ? experimental : kept).map { .model($0, header: nil, role: nil) }
        }
        return items
    }

    /// AD-124: pinned items first, each group in its original order. Searching
    /// keeps the original order.
    static func pinnedFirst<Item>(_ items: [Item], pinned: Set<String>, searching: Bool,
                                  id: (Item) -> String) -> [Item] {
        guard !searching, !pinned.isEmpty else { return items }
        return items.filter { pinned.contains(id($0)) } + items.filter { !pinned.contains(id($0)) }
    }

    /// Every entry except retired ones the user does not rely on.
    static func offered(_ entries: [ModelEntry], inUse: Set<String>) -> [ModelEntry] {
        entries.filter { !$0.retired || inUse.contains($0.id) }
    }

    static var firstRunEntry: ModelEntry {
        if let nano = ASRConfig.firstRunModel(for: systemLanguage),
           let entry = entries.first(where: { $0.isSelected(nano.config) }) { return entry }
        return entry(recommendation.model)
    }

    /// Measured choices for Models and the setup picker (AD-074). Renders inject
    /// the system language and memory so both cases can be inspected on any Mac.
    static var recommendation: LocalSpeechRecommendation { shortlist.recommendation }

    /// The rule's choice behind `recommendation`, with each alternative's label
    /// and whether the measurement found it the most accurate (AD-098).
    static var recommendationChoice: LocalSpeechRecommendation.Choice {
        LocalSpeechRecommendation.rule(for: systemLanguage).choice(physicalMemory: physicalMemory)
    }

    /// The compact set Models opens with (AD-071), for the same language and memory.
    static var shortlist: LocalModelShortlist {
        .make(languageCode: systemLanguage, physicalMemory: physicalMemory)
    }

    static var systemLanguage: String? {
        RenderMode.value("SYSTEM_LANGUAGE") ?? LocalSpeechRecommendation.systemLanguageCode
    }

    /// Whether Chinese is among the user's languages (or a render's system
    /// language). Chinese-only strengths are shown only to those users.
    static var speaksChinese: Bool {
        if let rendered = RenderMode.value("SYSTEM_LANGUAGE") { return LocalSpeechRecommendation.normalized(rendered) == "zh" }
        return SystemLanguages.preferred.contains { LocalSpeechRecommendation.normalized($0) == "zh" }
    }

    static var physicalMemory: UInt64 {
        RenderMode.value("MEMORY_GB").flatMap { UInt64($0) }.map { $0 << 30 } ?? ProcessInfo.processInfo.physicalMemory
    }

    @MainActor static var languageCache: [String: SpeechLanguageList?] = [:]

    static func entry(_ model: LocalSpeechRecommendation.Model) -> ModelEntry {
        entries.first { $0.id == model.catalogueID }!
    }
}

/// Row geometry shared by the local and cloud tables.
enum ModelRowLayout {
    /// Between the selection mark, the brand tile and the model's text.
    static let identitySpacing: CGFloat = 16
    static let markWidth: CGFloat = 14
    static let brandSize: CGFloat = 24
    /// Where the model's text starts, so errors line up below it.
    static let textStart = markWidth + brandSize + identitySpacing * 2
    static let accessoryWidth: CGFloat = 16
    /// The selected row's recessed well sits this far inside the card edge,
    /// with corners concentric to the card's.
    static let wellInset: CGFloat = 4
    /// A plain native List keeps 17 points of column spacing outside its cells (8 leading,
    /// 9 trailing), even with zero row insets. Taking them back lines its rows up with the
    /// header, and with the rows of tables short enough not to scroll.
    static let listInsets = EdgeInsets(top: 0, leading: -8, bottom: 0, trailing: -9)
}

extension View {
    /// One row of a `ModelTable`, as wide as the card whether or not the table scrolls.
    func modelTableRow() -> some View {
        listRowInsets(ModelRowLayout.listInsets)
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }

    /// The model dictation uses sits in a recessed well, like the sidebar's
    /// selected page; hovering another row only tints it.
    func modelRowWell(selected: Bool, hovering: Bool) -> some View {
        background {
            let shape = RoundedRectangle(cornerRadius: Theme.cardRadius - ModelRowLayout.wellInset, style: .continuous)
            Group {
                if selected {
                    NeumorphicSurface(shape: shape, inset: true, depth: 2.5)
                } else if hovering {
                    shape.fill(Color.primary.opacity(0.03))
                }
            }
            .padding(ModelRowLayout.wellInset)
        }
    }
}

/// Shared column geometry keeps both tables aligned, including at the minimum window width.
struct ModelComparisonColumns<Identity: View, Speed: View, Accuracy: View, Cost: View, Accessory: View>: View {
    /// Takes the place of the rating and cost columns, so a download never changes the row's height.
    var status: AnyView?
    /// A failure's own button replaces the accessory.
    var statusCoversAccessory = false
    @ViewBuilder var identity: Identity
    @ViewBuilder var speed: Speed
    @ViewBuilder var accuracy: Accuracy
    @ViewBuilder var cost: Cost
    @ViewBuilder var accessory: Accessory
    @Environment(\.textScale) private var textScale
    @Environment(\.modelCostColumn) private var costColumn

    var body: some View {
        let widths = ModelColumnWidths.widths(textScale: textScale)
        HStack(alignment: .center, spacing: Theme.controlSpacing) {
            identity.frame(maxWidth: .infinity, alignment: .leading)
            let costWidth = costColumn == .storage ? widths.storage : widths.pricing
            if let status {
                let width = widths.speed + widths.accuracy + costWidth + Theme.controlSpacing * 2
                status.frame(width: statusCoversAccessory ? width + Theme.controlSpacing + ModelRowLayout.accessoryWidth : width,
                             alignment: .leading)
            } else {
                speed.frame(width: widths.speed, alignment: .leading)
                accuracy.frame(width: widths.accuracy, alignment: .leading)
                cost.frame(width: costWidth, alignment: .leading)
            }
            // Cloud rows have nothing to delete, so their names take that space too.
            if costColumn == .storage && (status == nil || !statusCoversAccessory) {
                accessory.frame(width: ModelRowLayout.accessoryWidth)
            }
        }
    }
}

/// Glyvox's relative rating of a local model, out of five. The numbers format
/// in the interface's digits, and translators order them (Arabic reads "3 من 5";
/// a bare "3 / 5" would show reversed in a right-to-left line).
enum ModelRating {
    static func label(_ value: Int) -> String {
        String(localized: "\(value) / \(5)", comment: "A model rating: %1$lld out of %2$lld")
    }
}

/// Memory amounts in the interface's digits and unit abbreviation ("3 GB", "3 Go").
enum MemoryAmount {
    static func gigabytes(_ value: Double) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(value * 1_000_000_000), countStyle: .decimal)
    }
}

/// Rating and cost column widths, shared by every model table so the local and
/// cloud tables stay aligned. Each column is its design width (growing at half the
/// text-size step, leaving model names most of the row) or, when a translation is
/// longer, the widest localized heading or value it shows at the current text size.
@MainActor
enum ModelColumnWidths {
    struct Widths: Equatable {
        var speed: CGFloat
        var accuracy: CGFloat
        /// Local sizes are short; only the cloud table needs room for prices.
        var storage: CGFloat
        var pricing: CGFloat
    }

    private static var cache: [CGFloat: Widths] = [:]

    static func widths(textScale: CGFloat) -> Widths {
        if let cached = cache[textScale] { return cached }
        let floor = 1 + (textScale - 1) / 2
        func font(_ style: TextStyle, _ weight: NSFont.Weight = .regular) -> NSFont {
            .systemFont(ofSize: TextStyle.scaled(style.size, by: textScale), weight: weight)
        }
        func widest(_ texts: [String], _ font: NSFont) -> CGFloat {
            texts.map { ($0 as NSString).size(withAttributes: [.font: font]).width.rounded(.up) }.max() ?? 0
        }
        // Values draw monospaced digits, which are wider than the proportional ones.
        func digits(_ style: TextStyle) -> NSFont {
            .monospacedDigitSystemFont(ofSize: TextStyle.scaled(style.size, by: textScale), weight: .regular)
        }
        let heading = font(.detail, .medium)
        let rating = digits(.supporting)
        let notRated = String(localized: "Not rated")
        // A price range takes two lines, broken after its dash, so one model with two prices
        // does not narrow every name in the table.
        let prices = ASRProviderKind.allCases.flatMap { SpeechModelInfo.models(for: $0) }
            .flatMap { $0.price.replacing(/[–〜]/) { "\($0.output)\n" }.components(separatedBy: "\n") }
        let widths = Widths(
            speed: max(40 * floor, widest([String(localized: "Speed")], heading),
                       widest([ModelRating.label(5), "888×", notRated], rating)),
            accuracy: max(44 * floor, widest([String(localized: "Accuracy")], heading),
                          widest([ModelRating.label(5), notRated, String(localized: "\(NumberText.percent(0.888)) WER")], rating)),
            storage: max(52 * floor, widest([String(localized: "Storage")], heading),
                         widest([String(localized: "Built in")], font(.detail)),
                         widest(["888.8 MB"], digits(.detail))),
            // Prices are measured, so a larger text size adds no spare room beside them.
            pricing: max(76, widest([String(localized: "Pricing")], heading), widest(prices, digits(.detail))))
        cache[textScale] = widths
        return widths
    }
}

/// Keep headings visible while the measured row content scrolls within one cap.
/// Short and empty results use only the space they need. The compact
/// recommended set (`capped` false) shows its few rows without an inner scroll.
/// Which cost a model table lists: local download sizes or cloud prices.
enum ModelCostColumn {
    case storage, pricing

    var title: String {
        switch self {
        case .storage: String(localized: "Storage")
        case .pricing: String(localized: "Pricing")
        }
    }
}

extension EnvironmentValues {
    @Entry var modelCostColumn: ModelCostColumn = .storage
}

/// Where a model table opens: at the model in use (AD-345).
struct ModelTableOpening {
    struct Row: Equatable {
        let id: String
        /// nil while the model is not in the list, as before OpenRouter's list has loaded.
        let position: Int?
    }

    /// Rows that load late can push the model away again, so the table may follow it this long.
    static let settleSeconds: TimeInterval = 3

    private var opened: (id: String?, at: Date)?
    private var stays = false

    /// The person is scrolling: from now on the table is theirs.
    mutating func personScrolled() { stays = true }

    /// The row to show now. Only the model in use when the table opened counts, so choosing
    /// another one never moves the list.
    mutating func target(_ inUse: Row?, now: Date = .now) -> (id: String, position: Int)? {
        let opened = self.opened ?? (id: inUse?.id, at: now)
        self.opened = opened
        guard !stays, let inUse, inUse.id == opened.id, let position = inUse.position, position > 0,
              (0...Self.settleSeconds).contains(now.timeIntervalSince(opened.at)) else { return nil }
        return (inUse.id, position)
    }
}

struct ModelTable<Rows: View>: View {
    let cost: ModelCostColumn
    let rowCount: Int
    var capped = true
    /// The model in use, or nil to open at the top.
    var inUse: ModelTableOpening.Row?
    @ViewBuilder var rows: Rows
    @State private var contentHeight = Theme.modelTableMaxHeight
    @State private var opening = ModelTableOpening()
    private var maxHeight: CGFloat { capped ? Theme.modelTableMaxHeight : .infinity }
    private var scrolls: Bool { capped || rowCount > 6 }

    var body: some View {
        Card(padding: 0) {
            ModelTableHeader(cost: cost)
                .environment(\.modelCostColumn, cost)
            RowDivider()
            ScrollViewReader { proxy in
                viewport
                    .onScrollPhaseChange { _, phase in
                        if phase == .interacting || phase == .tracking { opening.personScrolled() }
                    }
                    .onAppear { showModelInUse(proxy) }
                    // Again once the rows are laid out, since their heights differ, and when
                    // rows that loaded late moved it.
                    .task(id: inUse) {
                        try? await Task.sleep(for: .milliseconds(50))
                        if !Task.isCancelled { showModelInUse(proxy) }
                    }
            }
        }
    }

    /// By row ID, so a row of any height lands in the middle. The second row is usually in view
    /// already and then stays where it is. Never animated: see SettingsSearchScaffold.
    private func showModelInUse(_ proxy: ScrollViewProxy) {
        guard scrolls, let row = opening.target(inUse) else { return }
        var jump = Transaction()
        jump.disablesAnimations = true
        withTransaction(jump) { proxy.scrollTo(row.id, anchor: row.position > 1 ? .center : nil) }
    }

    private var viewport: some View {
        Group {
            if rowCount > 6 {
                // Native List virtualizes rows and owns accessibility
                // scrolling without traversing a lazy SwiftUI identity tree.
                List {
                    rows
                        .modelTableRow()
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .contentMargins(0, for: .scrollContent)
                .environment(\.defaultMinListRowHeight, 60)
            } else {
                ScrollView(.vertical) {
                    VStack(spacing: 0) { rows }
                        .onGeometryChange(for: CGFloat.self) { [maxHeight] in
                            min($0.size.height, maxHeight)
                        } action: { contentHeight = $0 }
                }
            }
        }
        .frame(height: rowCount > 6 ? Theme.modelTableMaxHeight : min(contentHeight, maxHeight))
        .scrollBounceBehavior(.basedOnSize)
        .environment(\.modelCostColumn, cost)
        #if DEBUG
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
            ModelsPerformanceVerification.noteViewport($0)
        }
        #endif
    }
}

struct ModelTableHeader: View {
    let cost: ModelCostColumn
    var body: some View {
        ModelComparisonColumns {
            Text("Model")
        } speed: {
            Text("Speed")
        } accuracy: {
            Text("Accuracy")
        } cost: {
            Text(cost.title)
        } accessory: {
            Color.clear.frame(height: 1)
        }
        .appFont(.detail, weight: .medium)
        .foregroundStyle(.secondary)
        .padding(Theme.cardPadding)
    }
}

struct ModelMetric: View {
    let title: String
    let fraction: Double?
    let label: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SegmentMeter(fraction: fraction)
            Text(label).appFont(.supporting).monospacedDigit().foregroundStyle(.secondary)
        }
        .help(detail)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): \(label). \(detail)")
        .accessibilityAddTraits(.isStaticText)
    }
}

struct CloudModelRow: View {
    @Environment(AppContainer.self) private var container
    let preset: EndpointPreset.Speech
    let model: SpeechModelInfo
    @State private var hovering = false

    /// The row's stable key, shared with the language cache and pins (AD-124).
    private var pinID: String { "\(preset.id)/\(model.id)" }

    /// The same policy the recording check applies to this provider and model.
    private var languageInfo: ModelLanguageInfo {
        var config = ASRConfig()
        config.select(preset.kind)
        config.selectModel(model.id)
        return ModelLanguageInfo.make(id: pinID, title: model.title, config: config)
    }

    /// The current speech settings pointed at this row's model, so live text is
    /// judged with the language the recording would use.
    private var rowConfig: ASRConfig {
        var config = container.settings.asr
        config.select(preset.kind)
        config.selectModel(model.id)
        return config
    }

    var body: some View {
        let selected = container.settings.asr.kind == preset.kind && container.settings.asr.speechModelID == model.id
        let live = ModelSpeechPreview.showsLiveText(rowConfig)
            ? (ModelSpeechPreview.liveTextBecomesTranscript(rowConfig) ? LiveTextBadge.Cloud.becomesTranscript : .billedTwice) : nil
        let languages = languageInfo
        let retirement = ModelRetirementTag(rowConfig, dates: container.settings.openRouterDates)
        ModelComparisonColumns {
            HStack(spacing: 4) {
                HStack(spacing: ModelRowLayout.identitySpacing) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 14))
                        .foregroundStyle(selected ? Color.accentColor : .secondary)
                    ModelBrandIcon(brand: .speech(model, hostedBy: preset.kind))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: model.title.keepingHyphenatedWords).appFont(.body, weight: .medium)
                        Text(preset.name).supportingText()
                        ModelLanguageTag(info: languages)
                        if let retirement { retirement }
                        if let live { LiveTextBadge(cloud: live) }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                // The info button and pin are controls of their own (AD-145).
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(String(localized: "\(model.title), hosted by \(preset.name), \(languages.label), \(model.quality), speed: \(model.speed), \(model.price)")
                                    + (retirement.map { ", " + $0.label } ?? "")
                                    + (live == nil ? "" : ", " + String(localized: "Live text")))
                .accessibilityValue(selected ? "Selected" : "Not selected")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { choose() }
                .help(FailureText.sentences(model.qualityDetail, model.speedDetail))
                .frame(maxWidth: .infinity, alignment: .leading)
                ModelInfoButton(info: { ModelInfo(preset: preset, model: model, languages: languages, dates: container.settings.openRouterDates) },
                                title: model.title, rowHovered: hovering)
                ModelPinButton(id: pinID, title: model.title, rowHovered: hovering)
            }
        } speed: {
            ModelMetric(title: String(localized: "Speed"), fraction: speedFraction,
                        label: model.realtimeSpeedFactor.map { "\($0.formatted())×" } ?? String(localized: "Not rated"),
                        detail: model.speedDetail)
        } accuracy: {
            ModelMetric(title: String(localized: "Accuracy"), fraction: model.wordErrorRate.map { 1 - $0 / 100 },
                        label: model.wordErrorRate.map { String(localized: "\(NumberText.percent($0 / 100)) WER") } ?? String(localized: "Not rated"),
                        detail: FailureText.sentences(model.qualityDetail, model.wordErrorRate == nil ? String(localized: "No numeric rating is available.")
                            : String(localized: "WER is word error rate; lower is better.")))
        } cost: {
            Text(model.price).appFont(.detail).monospacedDigit().foregroundStyle(.secondary)
                .help(model.billing)
        } accessory: {
            EmptyView()
        }
        .padding(Theme.cardPadding)
        .modelRowWell(selected: selected, hovering: hovering)
        // AD-122: anywhere in the row chooses the model; the info button
        // (AD-145) and the pin (AD-124) keep their own clicks.
        .contentShape(Rectangle())
        .onTapGesture { choose() }
        .onHover { hovering = $0 }
    }

    private func choose() {
        var config = container.settings.asr
        config.select(preset.kind)
        config.selectModel(model.id)
        container.settings.chooseSpeech(config)
    }

    private var speedFraction: Double? {
        guard let factor = model.realtimeSpeedFactor,
              let fastest = SpeechModelInfo.models(for: preset.kind).compactMap(\.realtimeSpeedFactor).max(),
              fastest > 0 else { return nil }
        return factor / fastest
    }
}

/// One cell of the local models table (AD-071).
enum LocalModelItem: Identifiable {
    enum Header { case pinned, recommended, recommendedForMemory, yourModels, verified }
    /// `role` is set for the compact recommended set and names its one label.
    case model(ModelEntry, header: Header?, role: LocalModelShortlist.Role?)
    /// `kept` counts Experimental rows listed while collapsed because they are in use.
    case experimental(count: Int, kept: Int, expanded: Bool, searching: Bool)

    var id: String {
        switch self {
        case .model(let entry, _, _): entry.id
        case .experimental: "experimental-disclosure"
        }
    }
}

struct LocalModelGroupHeader: View {
    let header: LocalModelItem.Header

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).appFont(.detail, weight: .semibold).foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            if header == .recommendedForMemory {
                Text("The smaller model comes first because this Mac has \(MemoryAmount.gigabytes(8)) of memory or less.").supportingText()
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.cardPadding)
        .padding(.top, 12)
    }

    private var title: String {
        switch header {
        case .pinned: String(localized: "ModelGroupPinned", defaultValue: "Pinned",
                             comment: "Heading above the speech models the user pinned to the top of the table")
        case .recommended, .recommendedForMemory: String(localized: "Recommended for your language")
        case .yourModels: String(localized: "Your models")
        case .verified: String(localized: "ModelGroupVerified", defaultValue: "Verified",
                               comment: "Heading above the group of verified models in the table")
        }
    }
}

/// Experimental models stay available but collapsed, so the table opens with
/// models Glyvox has tested. Searching includes them without a click.
struct ExperimentalModelsDisclosure: View {
    let count: Int
    var kept = 0
    let expanded: Bool
    let searching: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 8) {
                Image(systemName: "chevron.forward")
                    .font(.system(size: 11, weight: .semibold))
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .foregroundStyle(.secondary)
                    .frame(width: 14)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Experimental models (\(count))").appFont(.body, weight: .medium)
                    Text(searching ? String(localized: "Search results include experimental models.")
                         : kept > 0 ? String(localized: "Not yet tested end to end in Glyvox. Models you use or have downloaded stay listed.")
                         : String(localized: "Not yet tested end to end in Glyvox. They may fail to load or transcribe poorly."))
                        .supportingText().fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(Theme.cardPadding)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(!searching)
        .accessibilityLabel(Text("Experimental models (\(count))"))
        .accessibilityValue(expanded ? Text("Expanded") : Text("Collapsed"))
        .accessibilityHint(searching ? Text(verbatim: "") : Text("Shows or hides models Glyvox has not tested end to end."))
        .accessibilityIdentifier("models.experimental-disclosure")
    }
}

/// AD-124: pins a speech model to the top of its list in Models. A button of
/// its own, so its click wins over the row's whole-row click.
struct ModelPinButton: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.colorSchemeContrast) private var contrast
    /// `ModelEntry.id`, or "<preset id>/<model id>" for a cloud model.
    let id: String
    let title: String
    /// The row's hover, which brings an unpinned pin forward.
    let rowHovered: Bool

    var body: some View {
        let pinned = container.settings.pinnedSpeechModels.contains(id)
        Button {
            container.settings.setSpeechModel(id, pinned: !pinned)
        } label: {
            Image(systemName: pinned ? "pin.fill" : "pin")
                .font(.system(size: 12))
                .foregroundStyle(pinned ? Color.accentColor : Color.secondary)
                .opacity(pinned || rowHovered || contrast == .increased ? 1 : 0.4)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(pinned ? String(localized: "Unpin from the top of the list") : String(localized: "Pin to the top of the list"))
        .accessibilityLabel(String(localized: "Pin \(title)"))
        .accessibilityValue(pinned ? String(localized: "Pinned") : String(localized: "Not pinned"))
        .accessibilityIdentifier("models.pin.\(id)")
    }
}

/// Marks a speech model that shows text while you speak (AD-108).
struct LiveTextBadge: View {
    /// AD-123: what a cloud model's live text costs; nil for on-device models.
    enum Cloud { case becomesTranscript, billedTwice }
    var cloud: Cloud?

    var body: some View {
        Text("\(Image(systemName: "text.bubble.fill")) Live text")
            .appFont(.supporting, weight: .semibold)
            .foregroundStyle(Color.accentColor)
            // "Texto en directo" is 3 points too wide for a local row at Larger text.
            .lineLimit(1)
            .minimumScaleFactor(0.9)
            .help(help)
            .accessibilityHidden(true)
    }

    private var help: String {
        switch cloud {
        case nil: String(localized: "Shows text while you speak when Live preview uses Selected speech model")
        case .becomesTranscript?: String(localized: "With Selected speech model as the Live preview source, streams audio to the provider while you speak; live text becomes the transcript")
        case .billedTwice?: String(localized: "With Selected speech model as the Live preview source, streams audio to the provider while you speak, then sends the recording again, so it’s billed twice")
        }
    }
}

struct ModelRow: View {
    @Environment(AppContainer.self) private var container
    @Environment(\.colorSchemeContrast) private var contrast
    let entry: ModelEntry
    /// Why the entry is in the compact recommended set, if it is.
    var role: LocalModelShortlist.Role?
    /// The rows listed with this one, asked for only after a failed download.
    var listed: () -> [ModelEntry] = { [] }
    @State private var error: String?
    @State private var installed = false
    /// How much of an unfinished download is on disk.
    @State private var saved: Double?
    /// Better files than the installed ones, if any.
    @State private var newerFiles: ModelFileUpdate?
    @State private var checkingInstallation = true
    @State private var hovering = false
    @State private var confirmDelete = false

    private var progress: ModelDownloader.Progress? { container.downloads.jobs[entryConfig.engineID]?.progress }
    private var downloadState: ModelDownloadState? {
        ModelDownloadState(container.downloads.jobs[entryConfig.engineID], saved: installed ? nil : saved)
    }

    private var entryConfig: ASRConfig { entry.config(from: container.settings.asr) }
    /// Why dictation may use this model now, which protects its files.
    private var use: SpeechModelUse? { container.speechModelUse(entry.isSelected) }
    private var isSelectedForUse: Bool { use != nil }
    /// An unfinished file in Transcribe's queue still needs the files.
    private var isQueued: Bool { container.queueUses(entry.isSelected) }

    private var deleteHelp: String {
        switch use {
        case nil where isQueued:
            String(localized: "A file waiting to be transcribed needs this model. Let it finish or cancel it in Transcribe first.")
        case nil: String(localized: "Delete downloaded files")
        case .appRule(let profile)?:
            String(localized: "An app rule chooses the \(profile) profile, which uses this model. Choose another model in Profiles before deleting it.")
        case .appDefault?, .chosenProfile?:
            String(localized: "Choose another model in Models or the active profile before deleting this one")
        }
    }

    var body: some View {
        @Bindable var settings = container.settings
        #if DEBUG
        let _ = ModelsPerformanceVerification.noteRow(entry.id)
        #endif
        let selected = entry.isSelected(settings.asr)
        let download = downloadState
        VStack(alignment: .leading, spacing: 6) {
            ModelComparisonColumns(status: download.map { AnyView(ModelDownloadStatus(state: $0, retry: { self.download() }, discard: discard)) },
                                   statusCoversAccessory: download?.isFailed == true) {
                HStack(spacing: 4) {
                    HStack(spacing: ModelRowLayout.identitySpacing) {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 14))
                            .foregroundStyle(selected ? Color.accentColor
                                             : Color.secondary.opacity(contrast == .increased ? 1 : installed ? 0.6 : 0.3))
                        ModelBrandIcon(brand: entry.brand)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: entry.title.keepingHyphenatedWords).appFont(.body, weight: .medium)
                            // One visible label: why the model is recommended, or
                            // its strength elsewhere in the table.
                            if let label = strengthLabel {
                                Text("\(Image(systemName: label.symbol)) \(label.text)")
                                    .appFont(.supporting, weight: .medium)
                                    .mutedForeground(0.75)
                            }
                            tierAndTags
                            if showsLiveText { LiveTextBadge() }
                            loadStateLabel
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    // The info button and pin are controls of their own (AD-145).
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(accessibilityLabel)
                    .accessibilityValue(selected ? "Selected" : "Not selected")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { choose() }
                    .help("\(entry.vendor). \(entry.note) \(installed ? String(localized: "Use this model") : String(localized: "Download first"))")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    ModelInfoButton(info: { ModelInfo(entry: entry) }, title: entry.title, rowHovered: hovering)
                    ModelPinButton(id: entry.id, title: entry.title, rowHovered: hovering)
                }
            } speed: {
                ModelMetric(title: String(localized: "Speed"), fraction: entry.speed > 0 ? Double(entry.speed) / 5 : nil, label: entry.speed > 0 ? ModelRating.label(entry.speed) : String(localized: "Not rated"),
                            detail: entry.speed > 0 ? String(localized: "Glyvox's rough comparison of local models. Actual speed depends on your Mac.") : String(localized: "Not benchmarked in Glyvox."))
            } accuracy: {
                ModelMetric(title: String(localized: "Accuracy"), fraction: entry.accuracy > 0 ? Double(entry.accuracy) / 5 : nil, label: entry.accuracy > 0 ? ModelRating.label(entry.accuracy) : String(localized: "Not rated"),
                            detail: FailureText.sentences(entry.accuracy > 0 ? String(localized: "Glyvox's rough comparison of local models.")
                                     : String(localized: "Not benchmarked in Glyvox."), entry.note))
            } cost: {
                storageLabel
            } accessory: {
                actions
            }
            if let error {
                Text(error).appFont(.annotation).foregroundStyle(.orange).padding(.leading, ModelRowLayout.textStart)
            }
            if let notice = container.languageBlockNotice(for: entry, installed: installed || RenderMode.isActive) {
                Text(notice).supportingText().fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, ModelRowLayout.textStart)
                    .accessibilityIdentifier("models.language-block.\(entry.id)")
            }
            // A job without an error is running, or has just replaced the files.
            if installed, let newerFiles, updateJob == nil || updateJob?.error != nil {
                ModelNewerFilesRow(title: entry.title, update: newerFiles, job: updateJob) {
                    container.downloadNewerFiles(of: entryConfig)
                }
                .padding(.leading, ModelRowLayout.textStart)
            }
            // A profile with its own model keeps it, so "Use" would change nothing.
            if download?.isFailed == true, container.profiles.activeProfile.speechModel == nil,
               let host = ModelDownloadAlternative.host(among: listed(), selected: settings.asr, in: container.downloads),
               host.rowID == entry.id {
                let other = host.alternative.entry
                ModelDownloadAlternativeRow(alternative: host.alternative) { installed in
                    if installed { container.settings.chooseSpeech(other.config(from: settings.asr)) } else { container.downloadAndUse(other, fromBackup: true) }
                }
                .padding(.leading, ModelRowLayout.textStart)
            }
        }
        .padding(Theme.cardPadding)
        .modelRowWell(selected: selected, hovering: hovering)
        // AD-122: anywhere in the row chooses the model; the info button
        // (AD-145), the pin (AD-124) and the download, cancel and delete buttons keep their own clicks.
        .contentShape(Rectangle())
        .onTapGesture { choose() }
        .onHover { hovering = $0 }
        .task(id: progress != nil) {
            checkingInstallation = true
            let config = entryConfig, downloading = progress != nil
            if downloading { saved = nil }
            let result = await Task.detached(priority: .utility) { () -> (installed: Bool, saved: Double?, newerFiles: ModelFileUpdate?) in
                let installed = LocalModels.isInstalled(config)
                return (installed, installed || downloading ? nil : ModelDownloader.savedFraction(of: config), ModelFileUpdate(of: config))
            }.value
            guard !Task.isCancelled else { return }
            (installed, saved, newerFiles) = result
            #if DEBUG
            if let stage = RenderMode.value("NEWER_FILES") { previewNewerFiles(stage) }
            #endif
            if !installed, !downloading, RenderMode.value("DOWNLOAD") != nil { saved = 0.42 }
            checkingInstallation = false
        }
    }

    private var updateJob: ModelDownloadStore.Job? {
        container.downloads.jobs[entryConfig.engineID].flatMap { $0.isUpdate ? $0 : nil }
    }

    #if DEBUG
    /// `GLYVOX_RENDER_NEWER_FILES=offer|offline|refused`: Parakeet as if its older files were installed.
    private func previewNewerFiles(_ stage: String) {
        guard entryConfig.kind == .parakeet else { return }
        (installed, newerFiles) = (true, ModelFileUpdate(bytes: 671_607_391))
        if stage == "offline" { container.downloads.setPreviewFailure(ModelDownloader.DownloadError.offline, isUpdate: true, for: entryConfig) }
        if stage == "refused" { container.downloads.setPreviewFailure(ModelDownloader.DownloadError.checksumMismatch, isUpdate: true, for: entryConfig) }
    }
    #endif

    private var showsLiveText: Bool { ModelSpeechPreview.showsLiveText(entryConfig) }

    /// Downloaded models only: choosing one that is not installed does nothing.
    private func choose() {
        guard installed else { return }
        container.settings.chooseSpeech(entryConfig)
    }

    private var strengthLabel: (symbol: String, text: String)? {
        if let role { return role.label(for: ModelCatalogue.recommendation.reason) }
        return entry.highlight.map { ("star.fill", $0) }
    }

    /// Tier first, as a compact symbol and word, then runtime tags and the
    /// language tag, whose tooltip lists every supported language.
    private var tierAndTags: some View {
        let details = entry.tags.joined(separator: " · ")
        let tierText = Group {
            if let tier = entry.tier, tier == .experimental {
                Text(details.isEmpty ? "\(Image(systemName: tier.symbol)) \(tier.title)"
                     : "\(Image(systemName: tier.symbol)) \(tier.title) · \(details)")
            } else if !details.isEmpty {
                Text(details)
            }
        }
        .supportingText()
        .help(entry.tier == .experimental ? ModelTier.experimental.detail : "")
        let tag = ModelLanguageTag(info: entry.languageInfo)
        // One line when both fit beside each other; otherwise the tag goes below.
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { tierText.fixedSize(); tag }
            VStack(alignment: .leading, spacing: 4) { tierText; tag }
        }
    }

    private var accessibilityLabel: String {
        var parts = [String(localized: "Use \(entry.title)"), entry.provider]
        if let label = strengthLabel { parts.append(label.text) }
        if entry.tier == .experimental { parts.append(ModelTier.experimental.title) }
        parts.append(entry.languageInfo.label)
        parts += entry.tags
        if showsLiveText { parts.append(String(localized: "Live text")) }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder
    private var loadStateLabel: some View {
        if entry.isDownloadable, installed {
            switch container.engineStatus.state(for: entryConfig.engineID) {
            case .ready:
                HStack(spacing: 5) {
                    Circle().fill(Color.green).frame(width: 6, height: 6)
                    Text("In use").appFont(.annotation).foregroundStyle(.secondary)
                }
                .help(container.settings.idleUnloadMinutes == 0
                    ? "Loaded in RAM. Stays loaded until you unload it, switch models or quit the app, or until memory runs low."
                    : "Loaded in RAM. Unloads after \(container.settings.idleUnloadMinutes) idle minutes, when you switch models, when memory runs low, or when the app quits.")
            case .loading:
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini)
                    Text("Loading…").appFont(.annotation).foregroundStyle(.secondary)
                }
            case .failed(let message):
                Text("Load failed").appFont(.annotation).foregroundStyle(.orange).help(message)
            case .notLoaded:
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private var storageLabel: some View {
        switch entry.storage {
        case .download(let size):
            Text(size).appFont(.detail).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
        case .builtIn:
            Text("Built in").appFont(.detail).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var actions: some View {
        if progress != nil {
            Button { container.downloads.cancel(entryConfig) } label: {
                Image(systemName: "xmark.circle").font(.system(size: 15))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Cancel download")
            .accessibilityLabel("Cancel download of \(entry.title)")
        } else if checkingInstallation {
            ProgressView().controlSize(.mini).accessibilityLabel("Checking \(entry.title)")
        } else if !installed, entry.isDownloadable {
            Button { download() } label: {
                Image(systemName: "arrow.down.circle").font(.system(size: 16))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
            .help("Download")
            .accessibilityLabel("Download \(entry.title)")
        } else if installed, LocalModels.folder(for: entryConfig) != nil {
            Button { confirmDelete = true } label: { Image(systemName: "trash").font(.system(size: 12)) }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help(deleteHelp)
            .accessibilityLabel("Delete \(entry.title)")
            .disabled(isSelectedForUse || isQueued || container.pipeline.isBusy || container.engineStatus.hasPendingLoad(for: entryConfig.engineID))
            .confirmationDialog("Delete \(entry.title)?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { deleteFiles() }
            } message: {
                Text(storageMessage)
            }
        } else {
            Color.clear.frame(width: 14, height: 14)
        }
    }

    private var storageMessage: String {
        if case .download(let size) = entry.storage { return String(localized: "Frees \(size). You can download it again later.") }
        return String(localized: "You can download it again later.")
    }

    private func deleteFiles() {
        Task {
            do {
                try await container.deleteSpeechModel(entryConfig)
                error = nil
            } catch is SpeechModelDeletionBlock {
                // The button already says why; the model was put to use a moment ago.
            } catch {
                self.error = String(localized: "Could not delete the model files: \(error.localizedDescription)")
            }
            installed = LocalModels.isInstalled(entryConfig)
            // Home's Speech and App rules rows read measured facts: measure again now.
            await container.setupFacts.refresh(container.setupFactsInputs)
        }
    }

    /// Nil while nothing is on disk.
    private var discard: ModelDownloadStatus.Discard? {
        guard !installed, progress == nil, saved != nil else { return nil }
        return ModelDownloadStatus.Discard(model: entry.title) {
            do {
                try container.downloads.discard(entryConfig)
                saved = nil
                error = nil
            } catch {
                self.error = String(localized: "Could not delete the model files: \(error.localizedDescription)")
            }
            Task { await container.setupFacts.refresh(container.setupFactsInputs) }
        }
    }

    private func download() {
        error = nil
        container.downloadAndUse(entry)
    }
}

/// Why dictation may use a speech model now. Models never deletes the files of
/// one in use: the app default, the chosen profile's binding, or, with Choose
/// profile by app on, the binding of a profile an app rule chooses (AD-080).
enum SpeechModelUse: Equatable {
    case appDefault
    case chosenProfile
    /// The rule's profile, by its displayed name.
    case appRule(profile: String)
}

extension AppContainer {
    /// The first use of a speech model `matches` selects, or nil when no
    /// dictation would use it. In memory only.
    func speechModelUse(_ matches: (ASRConfig) -> Bool) -> SpeechModelUse? {
        if matches(settings.asr) { return .appDefault }
        if matches(speechConfig) { return .chosenProfile }
        guard profiles.choosesProfileByApp else { return nil }
        for rule in profiles.appRules {
            guard let profile = profiles.profiles.first(where: { $0.id == rule.profileID }) else { continue }
            if matches(profile.speechConfig(default: settings.asr)) { return .appRule(profile: profile.displayName) }
        }
        return nil
    }

    /// Why the files of a speech model stay for now, or nil when they can go.
    func deletionBlock(of config: ASRConfig) -> SpeechModelDeletionBlock? {
        func matches(_ other: ASRConfig) -> Bool { other.engineID == config.engineID }
        // Nothing can use an unfinished download yet.
        if LocalModels.isInstalled(config), let use = speechModelUse(matches) { return .inUse(use) }
        if downloads.jobs[config.engineID]?.progress != nil { return .downloading }
        if pipeline.isBusy || engineStatus.hasPendingLoad(for: config.engineID) { return .busy }
        return queueUses(matches) ? .queued : nil
    }

    /// Deletes a speech model, finished or not, for Models and the command line. A loaded one
    /// leaves memory first; nothing suspends between the last check and the deletion.
    func deleteSpeechModel(_ config: ASRConfig) async throws {
        if let block = deletionBlock(of: config) { throw block }
        if engineStatus.state(for: config.engineID) == .ready {
            await factory.unload(config.engineID)
            if let block = deletionBlock(of: config) { throw block }
            guard engineStatus.state(for: config.engineID) != .ready else { throw SpeechModelDeletionBlock.busy }
        }
        if LocalModels.isInstalled(config) { try LocalModels.remove(config) } else { try downloads.discard(config) }
        languageBlockedModels.remove(config.engineID)
    }
}

enum SpeechModelDeletionBlock: Error, Equatable {
    case inUse(SpeechModelUse)
    case downloading
    /// Dictation, Transcribe or a model load is running.
    case busy
    /// A transcription that has not finished needs it.
    case queued
}
