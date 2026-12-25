import AppKit
import SwiftUI

/// AppKit otherwise rejects Quit before the delegate runs while this sheet is open.
/// Only a cleanup currently writing data needs to prevent termination.
/// Other sheets use `allowsQuitting()`.
struct DataCleanupSheetWindow: NSViewRepresentable {
    let isRunning: Bool

    final class BackingView: NSView {
        var isRunning = false {
            didSet { configureWindow() }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            configureWindow()
        }

        private func configureWindow() {
            window?.preventsApplicationTerminationWhenModal = isRunning
        }
    }

    func makeNSView(context: Context) -> BackingView {
        let view = BackingView()
        view.isRunning = isRunning
        return view
    }

    func updateNSView(_ view: BackingView, context: Context) {
        view.isRunning = isRunning
    }
}

extension View {
    /// For a sheet: Quit, logging out and installing an update reach the app, which asks about
    /// anything that is not saved. Without this nothing happens at all (AD-363).
    func allowsQuitting() -> some View { background(DataCleanupSheetWindow(isRunning: false)) }
}
