import CoreAudio
import Foundation
import GlyvoxControl
import GlyvoxCore

/// Microphones, permissions, experiments, pages and updates.
@MainActor
enum DeviceHandlers {
    static let handlers: [String: ControlOperation] = [
        "microphones list": microphones, "microphones use": useMicrophone, "permissions": permissions,
        "experiments list": experiments, "experiments set": setExperiment, "open": open,
        "updates status": updates, "updates check": checkForUpdates, "updates set": setUpdates,
    ]

    // MARK: Microphones

    private static func describe(_ device: Microphone, _ container: AppContainer) -> JSONValue {
        let preference = container.settings.microphone
        return ["id": .string(device.uid), "name": .string(device.name), "transport": .string(transport(device)),
                "channels": .int(Int(device.inputChannelCount)), "selected": .bool(preference.uid == device.uid),
                "available": true]
    }

    private static func transport(_ device: Microphone) -> String {
        if device.isContinuity { return "continuity" }
        return switch device.transportType {
        case kAudioDeviceTransportTypeBuiltIn: "built-in"
        case kAudioDeviceTransportTypeUSB: "usb"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: "bluetooth"
        case kAudioDeviceTransportTypeVirtual: "virtual"
        case kAudioDeviceTransportTypeAggregate: "aggregate"
        case kAudioDeviceTransportTypeThunderbolt: "thunderbolt"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: "display"
        default: "other"
        }
    }

    private static func selection(_ container: AppContainer) -> JSONValue {
        let preference = container.settings.microphone
        let device = container.microphones.selected(preference)
        return ["id": .string(preference.uid ?? "default"),
                "name": .string(preference.uid == nil ? "System default" : device?.name ?? preference.name),
                "device": .optional(device?.name), "channel": .int((preference.channelIndex ?? 0) + 1),
                "available": .bool(device != nil)]
    }

    private static func microphones(_ context: ControlContext) async throws -> ControlResult {
        let container = context.container
        container.microphones.refresh()
        let preference = container.settings.microphone
        var list = container.microphones.devices.map { describe($0, container) }
        if let uid = preference.uid, !container.microphones.devices.contains(where: { $0.uid == uid }) {
            list.append(["id": .string(uid), "name": .string(preference.name), "transport": .null, "channels": .null,
                         "selected": true, "available": false])
        }
        return ControlResult(["selected": selection(container), "microphones": .array(list)])
    }

    private static func useMicrophone(_ context: ControlContext) async throws -> ControlResult {
        let container = context.container
        guard !container.pipeline.isBusy else {
            throw ControlError(.busy, "Finish the current recording before changing the microphone.")
        }
        container.microphones.refresh()
        let query = try context.arguments.required("microphone")
        var next = MicrophonePreference.systemDefault
        if ControlMatch.key(query) != "default" {
            let device = try ControlMatch.one(query, in: container.microphones.devices, kind: "microphone", next: "glyvox microphones list",
                                              id: \.uid, names: { [$0.name] },
                                              describe: { ["id": .string($0.uid), "name": .string($0.name)] })
            next = MicrophonePreference(uid: device.uid, name: device.name)
        }
        next = container.microphones.selection(next, preservingChannelFrom: container.settings.microphone)
        if let channel = context.arguments.int("channel") {
            let count = Int(container.microphones.selected(next)?.inputChannelCount ?? 0)
            guard channel <= count else {
                throw ControlError.invalid("That microphone has \(count) input channel\(count == 1 ? "" : "s").", next: "glyvox microphones list")
            }
            next.channelIndex = channel - 1
        }
        container.settings.microphone = next
        return ControlResult(["microphone": selection(container)])
    }

    // MARK: Permissions

    /// Both calls only read the current state, so macOS never asks for anything.
    private static func permissions(_ context: ControlContext) async throws -> ControlResult {
        let container = context.container
        container.permissions.refresh()
        let states = GeneralHandlers.permissionStates(container)
        func permission(_ id: String, _ name: String, _ state: String, _ page: String) -> JSONValue {
            ["id": .string(id), "name": .string(name), "state": .string(state), "next": .optional(state == "granted" ? nil : page)]
        }
        return ControlResult(["permissions": [
            permission("microphone", "Microphone", states.microphone, ReadinessChecks.microphonePage),
            permission("accessibility", "Text insertion", states.accessibility, ReadinessChecks.accessibilityPage),
        ]])
    }

    // MARK: Experiments

    private static func describe(_ feature: ExperimentalFeature, _ container: AppContainer) -> JSONValue {
        // The catalog's keys are the English text.
        ["id": .string(feature.rawValue), "name": .string(feature.title.key), "summary": .string(feature.detail.key),
         "enabled": .bool(container.experiments[feature])]
    }

    private static func experiments(_ context: ControlContext) async throws -> ControlResult {
        ControlResult(["experiments": .array(ExperimentalFeature.allCases.map { describe($0, context.container) })])
    }

    private static func setExperiment(_ context: ControlContext) async throws -> ControlResult {
        let feature = try ControlMatch.one(context.arguments.required("experiment"), in: ExperimentalFeature.allCases,
                                           kind: "experiment", next: "glyvox experiments list", id: \.rawValue,
                                           names: { [$0.title.key] }, describe: { .string($0.rawValue) })
        context.container.experiments[feature] = context.arguments.string("state") == "on"
        return ControlResult(["experiment": describe(feature, context.container)])
    }

    // MARK: Pages

    static let pages: [String: Page] = [
        "home": .home, "profiles": .profiles, "dictionary": .vocabulary, "history": .history,
        "transcribe": .meetings, "models": .models, "settings": .configuration,
    ]

    private static func open(_ context: ControlContext) async throws -> ControlResult {
        let name = try context.arguments.required("page")
        guard let page = pages[name] else { throw ControlError.notFound("page", name) }
        try CommandFailure.checkMayOpen(page, context.container)
        context.container.selectPage(page)
        context.container.showMainWindow()
        return ControlResult(["page": .string(name)])
    }

    // MARK: Updates

    static let unavailable = "This copy of Glyvox does not install public releases. Update it the way it was built."

    private static func describeUpdates(_ updates: AppUpdater) -> ControlResult {
        ControlResult([
            "available": .bool(updates.isStarted), "reason": .optional(updates.isStarted ? nil : unavailable),
            "automaticChecks": .bool(updates.automaticallyChecksForUpdates),
            "automaticDownloads": .bool(updates.automaticallyDownloadsUpdates),
            "lastChecked": .date(updates.lastCheckedAt),
        ])
    }

    private static func updates(_ context: ControlContext) async throws -> ControlResult {
        describeUpdates(context.container.updates)
    }

    private static func checkForUpdates(_ context: ControlContext) async throws -> ControlResult {
        let updates = context.container.updates
        guard updates.isStarted else { throw ControlError(.unsupported, unavailable) }
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        switch await updates.lookForUpdate() {
        case .found(let latest):
            return ControlResult(["version": .optional(version), "updateAvailable": true, "latest": .string(latest),
                                  "next": "Settings > Updates"])
        case .none:
            return ControlResult(["version": .optional(version), "updateAvailable": false, "latest": .optional(version), "next": .null])
        case .busy: throw ControlError(.busy, "Glyvox is dictating or already checking for updates.")
        case .failed: throw ControlError(.internal, "The update check failed. Check the internet connection and try again.")
        }
    }

    private static func setUpdates(_ context: ControlContext) async throws -> ControlResult {
        let updates = context.container.updates
        let checks = context.arguments.bool("automatic-checks"), downloads = context.arguments.bool("automatic-downloads")
        guard checks != nil || downloads != nil else {
            throw ControlError.invalid("Say what to change.", next: "glyvox help updates set")
        }
        guard updates.isStarted else { throw ControlError(.unsupported, unavailable) }
        guard downloads != true || (checks ?? updates.automaticallyChecksForUpdates) else {
            throw ControlError.invalid("Automatic downloads need automatic checks.", next: "glyvox updates set --automatic-checks")
        }
        if let checks { updates.setAutomaticChecks(checks) }
        if let downloads { updates.setAutomaticDownloads(downloads) }
        return describeUpdates(updates)
    }
}
