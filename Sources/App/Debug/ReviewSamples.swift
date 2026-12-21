#if DEBUG
import Foundation
import GlyvoxCore

/// Review-before-pasting fixtures (AD-190) in the interface language, for renders
/// and the native UI walkthrough. Built through the production comparison, except
/// `misheard`, whose evidence is the speech model's own (not reachable from here).
enum ReviewSamples {
    enum State: String, CaseIterable {
        /// One changed amount.
        case number
        /// A word the speech model was unsure of, typed in place.
        case misheard
        /// Three places; renders focus the second.
        case three
        /// More rows than fit: the list scrolls.
        case overflow
        /// Refinement dropped a negation.
        case removal
    }

    static func review(_ state: State, language: String = Bundle.main.preferredLocalizations.first ?? "en") -> DictationReview {
        let code = language.lowercased()
        if state == .misheard {
            let (text, word) = misheard(code)
            let range = (text as NSString).range(of: word)
            return DictationReview(original: text, proposed: text, items: [
                DictationReview.Item(reasons: [.uncertain], original: word, proposed: word, range: range,
                                     samples: 32_000..<96_000),
            ])
        }
        let (raw, final) = pair(state, code: code)
        return DictationReview(transcript: Transcript(text: raw, engine: "whisperkit:large-v3", latencyMs: 0),
                               final: final, sampleCount: 16_000 * 12)
    }

    private static func misheard(_ code: String) -> (String, String) {
        if code.hasPrefix("zh-hant") || code == "zh-tw" { return ("週五前把草稿寄給陳怡君。", "陳怡君") }
        if code.hasPrefix("zh") { return ("周五前把草稿发给陈怡君。", "陈怡君") }
        if code.hasPrefix("ja") { return ("金曜日までに下書きを真鍋さんに送ってください。", "真鍋") }
        if code.hasPrefix("es") { return ("Envía el borrador a Mara antes del viernes.", "Mara") }
        return ("Send the draft to Mara before Friday.", "Mara")
    }

    private static func pair(_ state: State, code: String) -> (String, String) {
        if state == .overflow {
            let digits = (1...15).map(String.init)
            let raw = digits.map { word(code, $0) }.joined(separator: separator(code))
            let final = digits.map { word(code, String(Int($0)! + 100)) }.joined(separator: separator(code))
            return (raw, final)
        }
        if code.hasPrefix("zh-hant") || code == "zh-tw" {
            switch state {
            case .number: return ("那個 報價單請改成三百份", "報價單請改成三千份。")
            case .removal: return ("這封信先不要轉寄給整個團隊", "這封信轉寄給整個團隊。")
            default: return ("報價單請改成三百份 五號以前先不要寄 我下午再確認一次",
                             "報價單請改成三千份，十五號以前寄出。我下午再確認一次。")
            }
        } else if code.hasPrefix("zh") {
            switch state {
            case .number: return ("那个 报价单请改成三百份", "报价单请改成三千份。")
            case .removal: return ("这封信先不要转发给整个团队", "这封信转发给整个团队。")
            default: return ("报价单请改成三百份 五号以前先不要寄 我下午再确认一次",
                             "报价单请改成三千份，十五号以前寄出。我下午再确认一次。")
            }
        } else if code.hasPrefix("ja") {
            switch state {
            case .number: return ("えーと 見積書は三百部に変更してください", "見積書は三千部に変更してください。")
            case .removal: return ("このメールはまだチーム全員に転送しないでください", "このメールはチーム全員に転送してください。")
            default: return ("見積書は三百部に変更して 五日より前には送らないでください",
                             "見積書は三千部に変更して、十五日より前に送ってください。")
            }
        } else if code.hasPrefix("es") {
            switch state {
            case .number: return ("este cambia el presupuesto a 300 unidades por favor",
                                  "Cambia el presupuesto a 3000 unidades, por favor.")
            case .removal: return ("por favor no reenvíes esto a todo el equipo",
                                   "Por favor, reenvía esto a todo el equipo.")
            default: return ("cambia el presupuesto a 300 unidades y no lo envíes antes del día 5",
                             "Cambia el presupuesto a 3000 unidades y envíalo antes del día 15.")
            }
        } else {
            switch state {
            case .number: return ("um change the quote to 300 copies please", "Change the quote to 3,000 copies, please.")
            case .removal: return ("please don't forward this to the whole team", "Please forward this to the whole team.")
            default: return ("change the quote to 300 copies and don't send it before the 5th",
                             "Change the quote to 3,000 copies and send it before the 15th.")
            }
        }
    }

    private static func word(_ code: String, _ number: String) -> String {
        if code.hasPrefix("zh") { return "第 \(number) 項" }
        if code.hasPrefix("ja") { return "\(number) 番" }
        if code.hasPrefix("es") { return "punto \(number)" }
        return "item \(number)"
    }

    private static func separator(_ code: String) -> String {
        code.hasPrefix("zh") || code.hasPrefix("ja") ? "、" : ", "
    }
}
#endif

#if DEBUG
import SwiftUI

/// The panel's content as renders and the accessibility audit see it; `focus`
/// moves to a later row once the view exists.
struct ReviewRender: View {
    @State private var session: ReviewSession
    let focus: Int?

    init(review: DictationReview, focus: Int? = nil) {
        _session = State(initialValue: ReviewSession(review: review))
        self.focus = focus
    }

    var body: some View {
        DictationReviewView(session: session)
            .task {
                guard let focus else { return }
                try? await Task.sleep(for: .milliseconds(100))
                session.focus(focus, announce: false)
            }
    }
}
#endif
