import Foundation

enum PhoneScratch {
    /// A test's own settings, in memory; the same `folder` opens the same settings again. Through a file, a test
    /// on a busy machine once read a value older than the one just written (AD-382). Only `KeyboardBridgeTests`,
    /// which is about sharing settings through the system, opens one.
    static func defaults(in folder: URL) -> UserDefaults {
        MemoryDefaults(folder.path, unwritten: folder.appendingPathComponent("unwritten").path)
    }
}
