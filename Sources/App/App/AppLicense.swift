import GlyvoxCore
import Foundation

@MainActor enum AppLicense {
    static func make(bundle: Bundle = .main, isolated: Bool = false) -> LicenseStore {
        let info = bundle.infoDictionary ?? [:]
        let channel = info["GlyvoxDistribution"] as? String ?? "community"
        // An unknown channel is a broken official build, never a free fallback.
        let distribution: LicenseStore.Distribution = isolated || channel == "community" ? .community : .official
        let config: PolarConfiguration?
        if let org = (info["GlyvoxPolarOrganization"] as? String).flatMap(UUID.init(uuidString:)),
           let benefits = (info["GlyvoxPolarBenefits"] as? String).flatMap(PolarConfiguration.parseBenefitIDs),
           let checkout = (info["GlyvoxCheckoutURL"] as? String).flatMap(PolarConfiguration.parseCheckoutURL),
           let portal = (info["GlyvoxCustomerPortalURL"] as? String).flatMap(PolarConfiguration.parsePortalURL),
           let days = (info["GlyvoxTrialDays"] as? String).flatMap(Int.init), (1...90).contains(days) {
            config = PolarConfiguration(organizationID: org, benefitIDs: benefits, checkoutURL: checkout, portalURL: portal, trialDays: days)
        } else { config = nil }
        return LicenseStore(distribution: distribution, configuration: config,
            storage: KeychainLicenseStorage(bundleID: bundle.bundleIdentifier ?? AppIdentity.bundleID))
    }
}
