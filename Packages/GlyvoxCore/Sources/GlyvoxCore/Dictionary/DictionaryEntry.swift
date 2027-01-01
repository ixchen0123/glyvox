import Foundation

/// A term the user wants spelled a specific way, plus the misheard forms
/// that should be rewritten to it.
public struct DictionaryEntry: Codable, Sendable, Identifiable, Equatable, Hashable {
    public var id: UUID
    public var term: String
    public var aliases: [String]
    public var caseSensitive: Bool
    /// True for a word that came with a list and that nobody has changed since (AD-471). Nil for every
    /// other word, and then the file says nothing about it.
    public var imported: Bool?

    public init(id: UUID = UUID(), term: String, aliases: [String] = [], caseSensitive: Bool = false, imported: Bool? = nil) {
        self.id = id
        self.term = term
        self.aliases = aliases
        self.caseSensitive = caseSensitive
        self.imported = imported
    }
}
