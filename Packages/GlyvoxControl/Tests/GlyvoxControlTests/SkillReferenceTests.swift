import Foundation
import XCTest
@testable import GlyvoxControl

/// Keeps the public skill in step with the catalogs.
final class SkillReferenceTests: XCTestCase {
    private static let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../../..").standardizedFileURL
    private static let skill = repository.appendingPathComponent("skills/glyvox")

    private func text(_ path: String) throws -> String {
        try String(contentsOf: Self.skill.appendingPathComponent(path), encoding: .utf8)
    }

    func testGeneratedPagesAreCurrent() throws {
        for page in SkillReference.pages {
            XCTAssertEqual(try text("references/\(page.file)") == page.text, true,
                           "\(page.file) is stale: run python3 scripts/generate-cli-reference.py")
        }
        for spec in CommandCatalog.all { XCTAssertTrue(SkillReference.commands.contains("### `\(spec.usage)`"), spec.id) }
        for spec in SettingsCatalog.all { XCTAssertTrue(SkillReference.settings.contains("| `\(spec.key)` |"), spec.key) }
    }

    /// Every command the handwritten pages show must parse, so a renamed option cannot linger there.
    func testHandwrittenCommandsParse() throws {
        var checked = 0
        for page in ["SKILL.md", "references/recipes.md", "references/output.md"] {
            for line in Self.commands(in: try text(page)) {
                checked += 1
                do { _ = try CommandLineParser.parse(line) } catch {
                    XCTFail("\(page): glyvox \(line.joined(separator: " ")): \(error.error.message)")
                }
            }
        }
        XCTAssertGreaterThan(checked, 40)
    }

    func testPublicExamplesParse() throws {
        let readme = try String(contentsOf: Self.repository.appendingPathComponent("README.md"), encoding: .utf8)
        let guide = try String(contentsOf: Self.repository
            .appendingPathComponent("apps/marketing/src/locales/en/guides/let-ai-agents-use-glyvox.astro"), encoding: .utf8)
        // The guide's code blocks are arrays of line strings; a line may continue in the next one.
        let literals = guide.matches(of: /"((?:[^"\\\n]|\\.)*)"/).map { $0.1.replacing("\\\\", with: "\\").replacing("\\\"", with: "\"") }
        let shell = "```sh\n" + literals.joined(separator: "\n") + "\n```"
        // The README keeps one example and links the guide for the rest.
        for (page, text, fewest) in [("README.md", readme, 1), ("the website guide", shell, 2)] {
            let lines = Self.commands(in: text)
            XCTAssertGreaterThanOrEqual(lines.count, fewest, page)
            for line in lines {
                XCTAssertNoThrow(try CommandLineParser.parse(line), "\(page): glyvox \(line.joined(separator: " "))")
            }
        }
        for span in guide.matches(of: /<code>glyvox ([^<]+)<\/code>/) {
            XCTAssertNotNil(CommandCatalog.match(CatalogTests.words(String(span.1))), "the website guide: glyvox \(span.1)")
        }
    }

    /// Every command an error suggests must parse, with `<…>` where the person fills something in.
    func testSuggestedCommandsParse() throws {
        var checked = 0
        for folder in ["Sources/App", "Packages/GlyvoxControl/Sources"] {
            let files = try XCTUnwrap(FileManager.default.enumerator(at: Self.repository.appendingPathComponent(folder), includingPropertiesForKeys: nil))
            for case let file as URL in files where file.pathExtension == "swift" {
                for text in Self.suggestions(in: try String(contentsOf: file, encoding: .utf8)) {
                    // The one placeholder that takes only certain words.
                    let suggestion = text.replacingOccurrences(of: "--agent value", with: "--agent claude")
                    guard let line = Self.command(in: suggestion), line.first != "value", line != ["help", "value"] else { continue }
                    checked += 1
                    do { _ = try CommandLineParser.parse(line) } catch {
                        XCTFail("\(file.lastPathComponent): \(suggestion): \(error.error.message)")
                    }
                }
            }
        }
        XCTAssertGreaterThan(checked, 80)
    }

    /// String literals that start with `next: "glyvox `, with every interpolation replaced by `value`.
    private static func suggestions(in source: String) -> [String] {
        source.ranges(of: "next: \"glyvox ").map { range in
            var text = "glyvox ", depth = 0, rest = source[range.upperBound...]
            while let character = rest.popFirst() {
                if depth > 0 {
                    depth += character == "(" ? 1 : character == ")" ? -1 : 0
                } else if character == "\\", rest.first == "(" {
                    rest.removeFirst()
                    depth = 1
                    text += "value"
                } else if character == "\\" {
                    if let escaped = rest.popFirst() { text.append(escaped) }
                } else if character == "\"" { break } else { text.append(character) }
            }
            return text
        }
    }

    /// Commands in `sh` blocks and in inline code that names `glyvox` or starts with a whole command.
    private static func commands(in text: String) -> [[String]] {
        var found: [[String]] = [], inBlock = false, pending = ""
        var prose = ""
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                inBlock = line == "```sh"
                continue
            }
            guard inBlock else {
                prose += line + " "
                continue
            }
            pending += line
            if pending.hasSuffix("\\") {
                pending.removeLast()
                continue
            }
            if let command = command(in: pending) { found.append(command) }
            pending = ""
        }
        for span in prose.matches(of: /`([^`]+)`/) {
            let code = String(span.1)
            let words = CatalogTests.words(code)
            guard !code.contains("…"), !code.hasSuffix("<command>") else { continue }
            if words.first == "glyvox", words.count > 1, !code.contains("<words>") {
                found.append(Array(words.dropFirst()))
            } else if let match = CommandCatalog.match(words), match.used < words.count {
                found.append(words)
            }
        }
        return found
    }

    /// The `glyvox` call in a shell line, without the pipe, redirection or comment around it.
    private static func command(in line: String) -> [String]? {
        for part in line.components(separatedBy: "|") {
            var words = CatalogTests.words(part.trimmingCharacters(in: .whitespaces))
            guard words.first == "glyvox" else { continue }
            words.removeFirst()
            // A comment or redirection ends the command; `<id>` is a placeholder value.
            if let end = words.firstIndex(where: {
                $0.hasPrefix("#") || $0.hasPrefix(">") || ($0.hasPrefix("<") && !$0.hasSuffix(">"))
            }) {
                words.removeSubrange(end...)
            }
            return words
        }
        return nil
    }
}
