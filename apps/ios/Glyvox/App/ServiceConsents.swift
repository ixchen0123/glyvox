import Foundation
import GlyvoxCore
import Observation
import Synchronization

/// Which online services may receive speech or text (AD-367). Each is asked about once, before it
/// receives anything, and the answer can be withdrawn. Services chosen by an earlier version were
/// never asked about, so they stay chosen but receive nothing until the person agrees.
@MainActor
@Observable
final class ServiceConsents {
    /// `OnlineService.id`s in the order they were agreed to. One this version does not know stays saved.
    private(set) var ids: [String]

    /// What the engines ask, on their own threads, right before they send.
    final class Ledger: Sendable {
        private let ids: Mutex<Set<String>>
        fileprivate init(_ ids: [String]) { self.ids = Mutex(Set(ids)) }
        fileprivate func replace(with new: [String]) { ids.withLock { $0 = Set(new) } }
        func allows(_ service: OnlineService) -> Bool { ids.withLock { $0.contains(service.id) } }
    }

    @ObservationIgnored let ledger: Ledger
    /// Stops what is on its way to a withdrawn service.
    @ObservationIgnored var onWithdraw: (OnlineService) -> Void = { _ in }
    @ObservationIgnored private let defaults: UserDefaults
    private static let key = "ios.agreedServices"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.stringArray(forKey: Self.key) ?? []
        ids = saved
        ledger = Ledger(saved)
    }

    var services: [OnlineService] { ids.compactMap(OnlineService.init(id:)) }

    func isAgreed(_ service: OnlineService) -> Bool { ids.contains(service.id) }

    func agree(to service: OnlineService) {
        guard !isAgreed(service) else { return }
        save(ids + [service.id])
    }

    /// Work under way stops and the next request is refused. The service stays chosen, so nothing changes to another by itself.
    func withdraw(_ service: OnlineService) {
        save(ids.filter { $0 != service.id })
        onWithdraw(service)
    }

    /// Does `action` at once when there is nothing to ask. Otherwise returns the question, whose
    /// Agree does it and whose Cancel leaves everything as it is.
    func asking(_ service: OnlineService?, _ action: @escaping @MainActor () -> Void) -> ConsentRequest? {
        guard let service, service.canReceive, !isAgreed(service) else {
            action()
            return nil
        }
        return ConsentRequest(service: service, action: action)
    }

    func agree(to request: ConsentRequest) {
        agree(to: request.service)
        request.action()
    }

    private func save(_ new: [String]) {
        ids = new
        ledger.replace(with: new)
        defaults.set(new, forKey: Self.key)
    }

    #if DEBUG
    /// Screenshots of chosen services show them as agreed to; nothing is saved.
    func debugAgree(to services: [OnlineService?]) {
        ids = ids + services.compactMap(\.?.id).filter { !ids.contains($0) }
        ledger.replace(with: ids)
    }
    #endif
}

extension OnlineService {
    /// Nothing to ask about a server without an address, or with one that is refused anyway.
    var canReceive: Bool { hasAddress && addressProblem == nil }
}

/// A question that waits for its answer, and what follows when the person agrees.
struct ConsentRequest {
    let service: OnlineService
    let action: @MainActor () -> Void
}
