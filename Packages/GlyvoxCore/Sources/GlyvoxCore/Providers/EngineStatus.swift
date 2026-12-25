import Foundation
import Observation

public enum EngineLoadState: Equatable, Sendable {
    case notLoaded
    case loading
    case ready
    case failed(String)

    public var label: String {
        switch self {
        case .notLoaded: return String(localized: "Not loaded", bundle: .module)
        case .loading: return String(localized: "Loading…", bundle: .module)
        case .ready: return String(localized: "Loaded", bundle: .module)
        case .failed(let m): return String(localized: "Failed: \(m)", bundle: .module)
        }
    }
}

/// Visible system status for every speech engine: what is in memory right now.
@MainActor
@Observable
public final class EngineStatus {
    public private(set) var states: [String: EngineLoadState] = [:]
    public private(set) var lastUsedAt: [String: Date] = [:]
    /// Which stopped load of a model has not returned yet.
    private var retiringLoads: [String: UUID] = [:]

    public init() {}

    public func state(for engineID: String) -> EngineLoadState { states[engineID] ?? .notLoaded }

    /// Cancelled native preparation may still be reading model files.
    public func hasPendingLoad(for engineID: String) -> Bool {
        state(for: engineID) == .loading || isRetiring(engineID)
    }

    /// New files make an earlier failure out of date, such as "not downloaded" (AD-323).
    public func noteInstalled(_ engineID: String) {
        if case .failed = state(for: engineID) { set(engineID, .notLoaded) }
    }

    func isRetiring(_ id: String) -> Bool { retiringLoads[id] != nil }

    func startRetiring(_ id: String, _ load: UUID) { retiringLoads[id] = load }

    /// The stopped load returned. The next load can already have begun when this arrives, and its
    /// state then stays: "Not loaded" over a running load also let its files be deleted.
    func endRetiring(_ id: String, _ load: UUID) {
        guard retiringLoads[id] == load else { return }
        retiringLoads[id] = nil
        // Requests that waited start afresh, and the reason to refuse others is gone, so
        // neither may stay on Home and Models.
        let state = state(for: id)
        if state == .loading || state == .failed(TranscriberError.modelLoadStillStopping.localizedDescription) { set(id, .notLoaded) }
    }

    /// The factory starts a load only after the stopped one returned.
    func startLoading(_ id: String) {
        retiringLoads[id] = nil
        set(id, .loading)
    }

    #if DEBUG
    public func setPreviewState(_ id: String, _ state: EngineLoadState) { set(id, state) }
    #endif

    func set(_ id: String, _ state: EngineLoadState, at date: Date = Date()) {
        states[id] = state
        if state == .ready { lastUsedAt[id] = date }
    }

    func touch(_ id: String, at date: Date = Date()) { lastUsedAt[id] = date }
}
