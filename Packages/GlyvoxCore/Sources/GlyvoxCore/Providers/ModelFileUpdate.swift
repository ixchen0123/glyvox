import Foundation

/// Newer files for a speech model that is already installed (AD-402). The older copy keeps
/// working, so Models only offers them, and only where Glyvox measured fewer mistakes with them.
public struct ModelFileUpdate: Equatable, Sendable {
    /// What the download transfers.
    public let bytes: Int64

    public var sizeLabel: String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal) }

    public init(bytes: Int64) { self.bytes = bytes }

    /// Nil unless the installed files are known to be the older ones. Reads file sizes, never
    /// contents; call it off the main actor. A file that cannot be read says nothing.
    public init?(of config: ASRConfig) {
        guard let model = ModelDownloader.sherpaModel(config.kind), model.olderFile != nil, LocalModels.isInstalled(config),
              Self.isOlder(model, at: LocalModels.sherpaFolder(for: model)) else { return nil }
        self.init(bytes: model.downloadBytes)
    }

    static func isOlder(_ model: SherpaTranscriber.Model, at folder: URL) -> Bool {
        guard let older = model.olderFile else { return false }
        // A URL can keep values it read before the file changed.
        let file = URL(fileURLWithPath: folder.appendingPathComponent(older.name).path)
        let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        return values?.isRegularFile == true && values?.fileSize == Int(older.bytes)
    }

    /// Where the new files meet, and where the older ones are for the moment before they go.
    static let exchangeExtension = "exchange"

    /// Puts verified files in the place of an installed model in one step, so no load ever finds
    /// files of both versions. A failure leaves the installed model and the downloaded files.
    static func exchange(_ parts: [PartialFile], for model: SherpaTranscriber.Model, at folder: URL, partials: URL) throws {
        let manager = FileManager.default
        let staging = partials.appendingPathComponent(model.folderName + "." + exchangeExtension, isDirectory: true)
        // An app that ended during an earlier exchange can have left it.
        if manager.fileExists(atPath: staging.path) { try manager.removeItem(at: staging) }
        var moved: [(from: URL, to: URL)] = []
        do {
            try manager.createDirectory(at: staging, withIntermediateDirectories: true)
            for part in parts {
                let place = staging.appendingPathComponent(part.file.name)
                try manager.moveItem(at: part.url, to: place)
                moved.append((part.url, place))
            }
            guard LocalModels.hasSherpa(model, at: staging) else { throw ModelDownloader.DownloadError.incomplete }
            guard renamex_np(staging.path, folder.path, UInt32(RENAME_SWAP)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            for file in moved { try? manager.moveItem(at: file.to, to: file.from) }
            try? manager.removeItem(at: staging)
            throw error
        }
        // The older files. What cannot go now is removed at a later launch (`PartialFile.removeStale`).
        try? manager.removeItem(at: staging)
    }
}
