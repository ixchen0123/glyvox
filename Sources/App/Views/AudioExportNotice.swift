import SwiftUI

/// Why saving audio to a file failed, on the pages that can save it.
struct AudioExportNotice: View {
    let exports: AudioExports

    var body: some View {
        if let message = exports.issue {
            InlineNotice(message) { Button("Dismiss") { exports.issue = nil } }
        }
    }
}
