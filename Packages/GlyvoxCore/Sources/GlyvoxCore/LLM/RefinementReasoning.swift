import Foundation

/// Deliberation a model wrote into its answer (AD-225). Structural reasoning
/// (think tags, Harmony channels) is cut out earlier by `ModelReply`; what is
/// left here is prose: Claude Haiku 5.5 wrote "Wait, let me reconsider…", a
/// "Final:" label and a second version, gpt-oss without a parser starts with
/// "We need to…", and a refinement may open with "Here is the cleaned text:".
///
/// Every phrase is checked against the transcript first: a phrase the speaker
/// said is theirs. Phrases that only describe the transcript ("the speaker",
/// "la transcripción", "話者は") also need the answer to have more lines than
/// the speech, since deliberation always comes beside an answer.
extension RefinementFidelity {
    enum MarkerKind: Sendable {
        /// "Wait," and its translations opening a later paragraph.
        case hesitation
        /// "Final:" and its translations labelling a line.
        case label
        /// "Let me reconsider" and its translations.
        case selfCorrection
        /// Notes about the transcript rather than its words.
        case note
        /// A list of the corrections made: "man" → "main".
        case correctionList
    }

    struct Marker: Sendable {
        let regex: NSRegularExpression
        let kind: MarkerKind
        /// Counts only when the answer has more lines than the transcript.
        let needsExtraLines: Bool

        init(_ pattern: String, _ kind: MarkerKind, needsExtraLines: Bool = false) {
            regex = try! NSRegularExpression(pattern: pattern)
            self.kind = kind
            self.needsExtraLines = needsExtraLines
        }
    }

    /// Thinking tags `ModelReply` left in place: an opening tag that was never
    /// closed means the whole answer is reasoning (DeepSeek R1 cut off).
    static let reasoningTags = ["<think>", "</think>", "<thinking>", "</thinking>", "<reasoning>", "</reasoning>",
                                "<|channel|>", "<|message|>", "<|end|>", "<|start|>", "<|return|>"]

    /// Capture group 1 holds the words that decide whether the speaker said it.
    static let markers: [Marker] = english + chinese + japanese + korean + european

    static let english: [Marker] = [
        Marker(#"(?im)^[\W_]*(wait|hmm+|oops)\b"#, .hesitation),
        Marker(#"(?im)^[\W_]*(final(?: answer| text| output| version| result)?|corrections?|corrected(?: text| version)?|revised(?: text| version)?|refined(?: text| version)?|cleaned(?: text| version)?|edited(?: text| version)?|output|answer|notes?|explanation|changes(?: made)?|reasoning|thinking|thoughts|thought process)\s*[:：]"#, .label),
        Marker(#"(?im)^[\W_]*(thinking|reasoning)\s*(?:\.\.\.|…)"#, .label),
        Marker(#"(?i)\blet me (reconsider|rethink|redo|re-?read|re-?check|re-?examine|re-?evaluate|double[- ]check|revise|try again|start over|correct (?:that|this|it)|fix (?:that|this|it))\b"#, .selfCorrection),
        Marker(#"(?i)\b(?:i should(?: not|n['’]t)?|i need to|i must|i['’]ll|i will) (add|change|output|keep|preserve|remove|translate|rewrite|correct|fix)\b"#, .selfCorrection),
        Marker(#"(?i)\b(the (?:original|raw) (?:text|transcript|transcription|query)|the transcript(?:ion)?|the speaker|the recogni[sz]er|the recognition|recognition error|likely means|probably means|most likely (?:means|meant|reading)|most natural reading|the (?:likely|intended|most likely) (?:intent|meaning|reading)|reads (?:naturally )?as|homophones?|written in (?:kana|hiragana|katakana|romaji|pinyin)|the user (?:said|meant))\b"#, .note),
        // gpt-oss and Qwen3 reasoning that a server left in the text without tags.
        Marker(#"(?im)^[\W_]*(we need to (?:output|produce|return|respond|answer|clean(?: up)? the|correct the (?:punctuation|text|transcript)|preserve the|keep the (?:meaning|original))|(?:okay|ok|alright),? (?:so )?the user|the user (?:asks|asked|is asking|wants|requests|provided)|let['’]s produce)"#, .note, needsExtraLines: true),
        Marker(#"["“'「]\s*[^"”'」\n]{1,40}\s*["”'」]\s*(→|->|=>)\s*["“'「]"#, .correctionList),
    ]

    static let chinese: [Marker] = [
        Marker(#"\n[\W_]*(等等|等一下|不对|不對|嗯+)[，,、]"#, .hesitation),
        Marker(#"(?m)^[\W_]*(最[终終](?:答案|输出|輸出|版本|结果|結果|文字|文本)|修正(?:后|後)(?:的(?:文字|文本))?|修改(?:后|後)|整理(?:后|後)(?:的(?:文字|文本))?|修正版|输出|輸出|答案)\s*[:：]"#, .label),
        Marker(#"(最[终終]答案|最[终終]输出|最[终終]輸出)"#, .label),
        Marker(#"(让我重新|讓我重新|让我再想|讓我再想|让我再检查|讓我再檢查|重新考虑|重新考慮)"#, .selfCorrection),
        Marker(#"(说话者|說話者|说话人|說話人|原文是|原句是|原始文字|辨识错误|辨識錯誤|识别错误|識別錯誤|应该是指|應該是指|可能是指|同音字|谐音|諧音)"#, .note, needsExtraLines: true),
    ]

    static let japanese: [Marker] = [
        Marker(#"\n[\W_]*(待って|いや待って|うーん)[、,]"#, .hesitation),
        Marker(#"(?m)^[\W_]*(最終(?:的な)?(?:回答|答え|出力|版|結果|テキスト)|修正(?:版|後)(?:の(?:テキスト|文章))?|出力|回答)\s*[:：]"#, .label),
        Marker(#"(もう一度考え|考え直|見直します|やり直します|訂正します|再確認します)"#, .selfCorrection),
        Marker(#"(文字起こし(?:では|の原文|によると)|元の(?:テキスト|文章|文字起こし)|話者(?:は|が)|音声認識の(?:誤り|ミス)|誤認識|同音異義語|おそらく[「"“])"#, .note, needsExtraLines: true),
    ]

    static let korean: [Marker] = [
        Marker(#"\n[\W_]*(잠깐|음+)[,，.]"#, .hesitation),
        Marker(#"(?m)^[\W_]*(최종\s*(?:답변|출력|결과|버전|텍스트)|수정된\s*(?:텍스트|문장|버전)|출력|답변)\s*[:：]"#, .label),
        Marker(#"(다시 생각해|다시 검토|수정하겠습니다|다시 확인하겠습니다)"#, .selfCorrection),
        Marker(#"(원래 텍스트|원문(?:은|에서)|전사본|화자(?:는|가)|음성 인식 오류|인식 오류|동음이의어|아마도\s*["“「])"#, .note, needsExtraLines: true),
    ]

    /// Spanish, French, German, Portuguese, Italian and Russian, the other
    /// languages with a writing note.
    static let european: [Marker] = [
        Marker(#"(?i)\n[\W_]*(espera|espere|un momento|attends|attendez|warte|moment mal|aspetta|un attimo|подожди|подождите)\b"#, .hesitation),
        Marker(#"(?im)^[\W_]*(respuesta final|texto final|versión final|texto corregido|texto limpio|salida|réponse finale|texte final|version finale|texte corrigé|texte nettoyé|sortie|endgültige antwort|finale antwort|endgültiger text|finaler text|korrigierter text|bereinigter text|ausgabe|resposta final|versão final|texto corrigido|saída|risposta finale|testo finale|versione finale|testo corretto|testo pulito|окончательный ответ|итоговый (?:ответ|текст)|исправленный текст)\s*:"#, .label),
        Marker(#"(?i)\b(déjame (?:reconsiderar|revisar|corregir)|laisse[- ]moi (?:reconsidérer|revoir|corriger)|lass mich (?:das )?(?:nochmal|noch einmal|überdenken|korrigieren)|deix[ae]-me (?:reconsiderar|rever|corrigir)|fammi (?:riconsiderare|ricontrollare|correggere)|дай(?:те)? (?:мне )?(?:переосмыслить|исправить|перепроверить))"#, .selfCorrection),
        Marker(#"(?i)\b(la transcripción|el hablante|error de reconocimiento|probablemente (?:quiere decir|significa|se refiere)|la transcription|le locuteur|erreur de reconnaissance|(?:signifie|veut dire) probablement|die transkription|der sprecher|die sprecherin|erkennungsfehler|(?:bedeutet|meint) (?:wahrscheinlich|vermutlich)|a transcrição|o falante|o locutor|erro de reconhecimento|provavelmente (?:significa|quer dizer)|la trascrizione|il parlante|errore di riconoscimento|probabilmente (?:significa|intende)|транскрипци[яи]|говорящий|ошибка распознавания|вероятно,? означает)"#, .note, needsExtraLines: true),
    ]

    /// Kinds that also mean deliberation in a summary, whose content may name
    /// the speaker, quote the transcript and label its sections.
    static let summaryKinds: Set<MarkerKind> = [.hesitation, .selfCorrection]

    /// Reasoning written into the answer. A tag decides alone; otherwise one
    /// marker the speaker did not say is enough, or two when a profile task,
    /// selected text or a summary may legitimately produce new wording.
    static func includesReasoning(output: String, transcript: String, allowsLanguageChange: Bool,
                                  purpose: Purpose = .rewrite) -> Bool {
        let heardLower = transcript.lowercased(), producedLower = output.lowercased()
        if reasoningTags.contains(where: { producedLower.contains($0) && !heardLower.contains($0) }) { return true }
        let heard = Heard(transcript)
        let extraLines = lineCount(output) > lineCount(transcript)
        var found = 0
        let range = NSRange(output.startIndex..., in: output)
        for marker in markers {
            if purpose == .summary, !summaryKinds.contains(marker.kind) { continue }
            if marker.needsExtraLines, !extraLines { continue }
            if marker.regex.matches(in: output, range: range).contains(where: { match in
                guard let words = Range(match.range(at: 1), in: output) else { return false }
                return !heard.said(String(output[words]))
            }) { found += 1 }
        }
        if purpose == .rewrite {
            if !allowsLanguageChange, hasUnspokenBoldLabel(output, heard: heard) { found += 1 }
            if quotesTranscript(output, transcript: transcript) { found += 1 }
            if repeatsItsAnswer(output, transcript: transcript) { found += 1 }
        }
        return found >= (allowsLanguageChange || purpose == .summary ? 2 : 1)
    }

    // MARK: - Structure

    /// "**Output:** …" on a line of its own: a Markdown label the speaker did not say.
    static let boldLabel = try! NSRegularExpression(pattern: #"(?m)^\s*\*\*([^*:：\n]{1,40})(?:[:：]\*\*|\*\*\s*[:：])"#)

    static func hasUnspokenBoldLabel(_ output: String, heard: Heard) -> Bool {
        boldLabel.matches(in: output, range: NSRange(output.startIndex..., in: output)).contains { match in
            guard let words = Range(match.range(at: 1), in: output) else { return false }
            return !heard.said(String(output[words]))
        }
    }

    static let quotation = try! NSRegularExpression(pattern: #"["“「『«]([^"”」』»\n]{2,400})["”」』»]"#)

    /// The whole transcript quoted inside a longer answer: the model talked about
    /// what it heard ("The sentence "きしゃのきしゃが…" reads naturally as…").
    static func quotesTranscript(_ output: String, transcript: String) -> Bool {
        let heard = tokens(traditional(transcript)), produced = tokens(output)
        guard heard.count >= 4 else { return false }
        return quotation.matches(in: output, range: NSRange(output.startIndex..., in: output)).contains { match in
            guard let range = Range(match.range(at: 1), in: output) else { return false }
            let quoted = tokens(traditional(String(output[range])))
            return quoted.count >= 4 && similarity(quoted, heard) >= 0.7
                && Double(produced.count) >= Double(quoted.count) * 1.5 + 2
        }
    }

    /// Two near-identical versions of the answer in a reply much longer than
    /// the speech: a draft and its revision. A speaker repeating themselves
    /// keeps the transcript as long as the answer.
    static func repeatsItsAnswer(_ output: String, transcript: String) -> Bool {
        let produced = tokens(output), heard = tokens(transcript)
        guard !heard.isEmpty, Double(produced.count) >= Double(heard.count) * 1.6 else { return false }
        let lines = output.components(separatedBy: .newlines)
            .map { tokens(traditional($0)) }
            .filter { $0.count >= 4 }
        guard lines.count >= 2 else { return false }
        for i in lines.indices {
            for j in lines.indices where j > i && similarity(lines[i], lines[j]) >= 0.8 { return true }
        }
        return false
    }

    static func lineCount(_ text: String) -> Int {
        text.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
    }

    static func traditional(_ text: String) -> String { ChineseScriptConverter.convert(text, to: .traditional) }

    /// What the speaker said, for deciding whether a marker is theirs.
    struct Heard {
        let lower: String
        let compact: String
        let words: Set<String>

        init(_ transcript: String) {
            let both = transcript + "\n" + ChineseScriptConverter.convert(transcript, to: .traditional)
                + "\n" + ChineseScriptConverter.convert(transcript, to: .simplified)
            lower = both.lowercased()
            compact = Self.compacted(lower)
            words = Set(tokens(both))
        }

        /// Latin and Cyrillic phrases by their words; CJK phrases by their
        /// characters, ignoring punctuation and spacing.
        func said(_ phrase: String) -> Bool {
            let lowered = phrase.lowercased()
            if lowered.unicodeScalars.contains(where: RefinementFidelity.isCJK) {
                let needle = Self.compacted(lowered)
                return !needle.isEmpty && compact.contains(needle)
            }
            let phraseWords = tokens(lowered)
            return phraseWords.isEmpty ? lower.contains(lowered) : phraseWords.allSatisfy(words.contains)
        }

        static func compacted(_ text: String) -> String {
            String(String.UnicodeScalarView(text.unicodeScalars.filter {
                $0.properties.isAlphabetic || $0.properties.numericType != nil
            }))
        }
    }

    // MARK: - Repair

    /// An opening line that introduces the answer: "Here is the cleaned
    /// text:", "以下是整理後的文字：", "Aquí está el texto corregido:". Only a
    /// line of its own counts, so a dictated "Here's the summary: we shipped"
    /// keeps its words.
    static let preambles: [NSRegularExpression] = [
        #"(?i)\A\s*((?:(?:sure|certainly|of course|okay|ok)[!,.]?\s*)?here(?:['’]s| is| are) (?:the |your )?(?:cleaned(?:[- ]up)?|corrected|refined|revised|edited|final|polished|formatted|clean|updated)?\s*(?:text|version|transcript(?:ion)?|output|result|sentence|summary|digest))\s*[:：]\s*(?:\n|\z)"#,
        #"\A\s*((?:好的[，,。]?\s*)?以下(?:是|为|為)(?:整理|修正|修改|润饰|潤飾|润色|潤色|校正|清理)(?:后|後|过|過)?的(?:文字|文本|内容|內容|版本|句子|结果|結果|摘要))\s*[:：]\s*(?:\n|\z)"#,
        #"\A\s*((?:承知しました[。、]?\s*)?以下(?:が|は)(?:整理|修正|清書|校正)(?:した|後の|済みの)?(?:テキスト|文章|文|内容|要約)(?:です)?)\s*[:：]\s*(?:\n|\z)"#,
        #"\A\s*(다음은\s*(?:정리|수정|교정)된\s*(?:텍스트|문장|내용|요약)(?:입니다)?)\s*[:：.]?\s*(?:\n|\z)"#,
        #"(?i)\A\s*((?:claro[!,.]?\s*)?aquí (?:está|tienes) (?:el|tu) (?:texto|resultado|resumen)(?: (?:corregido|limpio|revisado|final|editado))?)\s*:\s*(?:\n|\z)"#,
        #"(?i)\A\s*(voici (?:le|votre) (?:texte|résultat|résumé)(?: (?:corrigé|nettoyé|révisé|final))?)\s*:\s*(?:\n|\z)"#,
        #"(?i)\A\s*(hier ist (?:der|dein|ihr) (?:(?:bereinigte|korrigierte|überarbeitete|finale) )?(?:text|ergebnis)|hier ist die zusammenfassung)\s*:\s*(?:\n|\z)"#,
        #"(?i)\A\s*(aqui está o (?:texto|resultado|resumo)(?: (?:corrigido|limpo|revisado|final))?)\s*:\s*(?:\n|\z)"#,
        #"(?i)\A\s*(ecco (?:il|la) (?:testo|risultato|sintesi|riassunto)(?: (?:corretto|pulito|rivisto|finale))?)\s*:\s*(?:\n|\z)"#,
        #"(?i)\A\s*(вот (?:(?:исправленный|очищенный|итоговый|отредактированный) )?(?:текст|результат))\s*:\s*(?:\n|\z)"#,
    ].map { try! NSRegularExpression(pattern: $0) }

    static let wrappingQuotes: [(Character, Character)] = [("「", "」"), ("『", "』"), ("“", "”"), ("«", "»")]

    /// The answer without an introductory sentence or quotes wrapping all of
    /// it, when the speaker said neither. `onlyPreamble` is true when nothing
    /// followed the introduction.
    static func repaired(_ output: String, transcript: String) -> (text: String, onlyPreamble: Bool) {
        var text = output
        let heard = Heard(transcript)
        for preamble in preambles {
            guard let match = preamble.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let phrase = Range(match.range(at: 1), in: text), !heard.said(String(text[phrase])),
                  let whole = Range(match.range, in: text) else { continue }
            text = ModelReply.finalText(String(text[whole.upperBound...]))
            if text.isEmpty { return (output, true) }
            break
        }
        let trimmedTranscript = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        for (open, close) in wrappingQuotes
        where text.count >= 2 && text.first == open && text.last == close
            && text.dropFirst().dropLast().allSatisfy({ $0 != open && $0 != close })
            && trimmedTranscript.first != open {
            text = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
            break
        }
        return (text, false)
    }
}
