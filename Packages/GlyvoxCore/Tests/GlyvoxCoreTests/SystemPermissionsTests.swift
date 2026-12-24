import AVFoundation
import Observation
import XCTest
@testable import GlyvoxCore

@MainActor
final class SystemPermissionsTests: XCTestCase {
    /// Grant and revocation refresh without restart or hotkey activity, and a fresh
    /// instance reads the current process rather than a previous grant.
    func testGrantAndRevocationRefreshAndFreshInstancesReadCurrentState() {
        var trusted = false
        var microphone: AVAuthorizationStatus = .notDetermined
        let permissions = SystemPermissions(checkAccessibility: { trusted ? .full : .none }, checkMicrophone: { microphone })
        var transitions = 0
        permissions.accessibilityDidChange = { transitions += 1 }
        trusted = true
        microphone = .authorized
        permissions.refresh()
        XCTAssertTrue(permissions.accessibilityGranted)
        XCTAssertEqual(permissions.microphone, .authorized)
        permissions.refresh()
        XCTAssertEqual(transitions, 1)
        trusted = false
        microphone = .denied
        permissions.refresh()
        XCTAssertFalse(permissions.accessibilityGranted)
        XCTAssertEqual(permissions.microphone, .denied)
        XCTAssertEqual(transitions, 2)

        let previous = SystemPermissions(checkAccessibility: { .full }, checkMicrophone: { .authorized })
        let replacement = SystemPermissions(checkAccessibility: { .none }, checkMicrophone: { .denied })
        XCTAssertTrue(previous.accessibilityGranted)
        XCTAssertFalse(replacement.accessibilityGranted)
    }

    /// Allowing only some apps leaves the default shortcut dead, so it is never "granted".
    func testAccessToSomeAppsIsNotAccess() {
        for (all, trusted, expected) in [(true, true, AccessibilityAccess.full), (false, true, .someApps), (false, false, .none),
                                         (true, false, .full)] {
            XCTAssertEqual(AccessibilityAccess.resolve(allApplications: { all }, trusted: { trusted }), expected)
        }
        // Before macOS 27.3 there is only all or nothing.
        XCTAssertEqual(AccessibilityAccess.resolve(allApplications: nil, trusted: { true }), .full)
        XCTAssertEqual(AccessibilityAccess.resolve(allApplications: nil, trusted: { false }), .none)

        // Each destination is asked about only when the answer depends on it.
        var asked: [String] = []
        let chosen = { (id: String) -> Bool? in asked.append(id); return id == "app.unknown" ? nil : id == "app.chosen" }
        XCTAssertEqual(AccessibilityAccess.full.covers("app.other", allowed: chosen), true)
        XCTAssertEqual(AccessibilityAccess.none.covers("app.chosen", allowed: chosen), false)
        XCTAssertNil(AccessibilityAccess.someApps.covers(nil, allowed: chosen))
        XCTAssertEqual(asked, [])
        XCTAssertEqual(AccessibilityAccess.someApps.covers("app.chosen", allowed: chosen), true)
        XCTAssertEqual(AccessibilityAccess.someApps.covers("app.other", allowed: chosen), false)
        XCTAssertNil(AccessibilityAccess.someApps.covers("app.unknown", allowed: chosen))
        XCTAssertEqual(asked, ["app.chosen", "app.other", "app.unknown"])

        var access = AccessibilityAccess.someApps
        var prompts = 0
        var transitions = 0
        let permissions = SystemPermissions(checkAccessibility: { access }, checkMicrophone: { .authorized },
                                            promptAccessibility: { prompts += 1 })
        permissions.accessibilityDidChange = { transitions += 1 }
        XCTAssertFalse(permissions.accessibilityGranted)
        permissions.requestAccessibility()
        XCTAssertEqual(prompts, 1)
        for next in [AccessibilityAccess.full, .someApps, .none] {
            access = next
            permissions.refresh()
            XCTAssertEqual(permissions.accessibility, next)
            XCTAssertEqual(permissions.accessibilityGranted, next == .full)
        }
        XCTAssertEqual(transitions, 3)
    }

    /// The constants are looked up by name, so a typo or a removed symbol must not go unnoticed.
    func testTheSystemOffersTheAllAppsCheckFrom27_3() {
        if #available(macOS 27.3, *) {
            XCTAssertNotNil(AccessibilityAccess.everyApplication)
        } else {
            XCTAssertNil(AccessibilityAccess.everyApplication)
        }
    }

    /// The prompt does not pretend permission was granted, and a permission change
    /// invalidates an observing view.
    func testPromptDoesNotPretendGrantAndChangesInvalidateObservers() {
        var prompts = 0
        var trusted = false
        let permissions = SystemPermissions(checkAccessibility: { trusted ? .full : .none }, checkMicrophone: { .authorized },
                                            promptAccessibility: { prompts += 1 })
        permissions.requestAccessibility()
        XCTAssertEqual(prompts, 1)
        XCTAssertFalse(permissions.accessibilityGranted)
        trusted = true
        permissions.requestAccessibility()
        XCTAssertTrue(permissions.accessibilityGranted)
        XCTAssertEqual(prompts, 1)

        var observedTrusted = false
        let observed = SystemPermissions(checkAccessibility: { observedTrusted ? .full : .none }, checkMicrophone: { .authorized })
        let changed = expectation(description: "SwiftUI observation invalidates")
        withObservationTracking {
            _ = observed.accessibilityGranted
        } onChange: {
            changed.fulfill()
        }
        observedTrusted = true
        observed.refresh()
        wait(for: [changed], timeout: 20)
    }
}
