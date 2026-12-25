import Foundation

enum PhoneScratch {
    /// A test's own settings, in memory; the same `folder` opens the same settings again. Only tests about sharing
    /// settings through the system open a file (`test-release.py` lists them): on CI one once stayed at an old value,
    /// for a reason not found yet (AD-382).
    static func defaults(in folder: URL) -> UserDefaults {
        MemoryDefaults(folder.path, unwritten: folder.appendingPathComponent("unwritten").path)
    }
}
