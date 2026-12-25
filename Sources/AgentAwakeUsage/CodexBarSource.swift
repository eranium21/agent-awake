import Foundation

/// Reads saved output of `codexbar usage --format json`. It never runs CodexBar itself.
enum CodexBarSource {
    private struct Payload: Decodable {
        var provider: String
        var source: String?
        var usage: Usage?
        var rateWindowLabels: Labels?
        var credits: Credits?
        var ageSeconds: Double?
    }

    private struct Labels: Decodable {
        var primary: String?
        var secondary: String?
        var tertiary: String?
    }

    private struct Usage: Decodable {
        var primary: Window?
        var secondary: Window?
        var tertiary: Window?
        var extraRateWindows: [NamedWindow]?
        var providerCost: Cost?
        var codexResetCredits: ResetInventory?
        var updatedAt: Date?
        var identity: Identity?
        var dataConfidence: String?
    }

    private struct Window: Decodable {
        var usedPercent: Double
        var windowMinutes: Int?
        var resetsAt: Date?
        var isSyntheticPlaceholder: Bool?
    }

    private struct NamedWindow: Decodable {
        var id: String
        var window: Window
        var usageKnown: Bool?
    }

    private struct Identity: Decodable {
        var providerID: String?
        var accountEmail: String?
        var accountOrganization: String?
        var loginMethod: String?
        var accountID: String?
    }

    private struct Credits: Decodable {
        var remaining: Double
        var updatedAt: Date?
        var balanceReadSucceeded: Bool?
    }

    private struct Cost: Decodable {
        var balance: Double?
        var currencyCode: String
        var updatedAt: Date?
    }

    private struct ResetInventory: Decodable {
        struct Credit: Decodable {
            var status: String
            var expires_at: Date?
        }
        var credits: [Credit]?
        var availableCount: Int?
        var updatedAt: Date?
    }

    static func observations(
        from data: Data,
        profiles: UsageProfiles?,
        machine: String?,
        policy: FreshnessPolicy
    ) throws -> [UsageObservation] {
        let decoder = UsageJSON.decoder()
        let payloads: [Payload]
        if let list = try? decoder.decode([Payload].self, from: data) {
            payloads = list
        } else if let single = try? decoder.decode(Payload.self, from: data) {
            payloads = [single]
        } else {
            throw UsageError.invalidInput("CodexBar")
        }

        return payloads.compactMap { payload in
            guard let provider = UsageProvider(rawValue: payload.provider) else { return nil }
            return observation(payload, provider: provider, profiles: profiles, machine: machine, policy: policy)
        }
    }

    private static func observation(
        _ payload: Payload,
        provider: UsageProvider,
        profiles: UsageProfiles?,
        machine: String?,
        policy: FreshnessPolicy
    ) -> UsageObservation {
        let usage = payload.usage
        let observedAt = observationTime(payload, policy: policy)
        let reported = usage.map { self.windows($0, labels: payload.rateWindowLabels) } ?? []
        let (windows, hasConflict) = UsageWindow.resolvingConflicts(reported)

        var profile: UsageProfiles.Profile?
        if let identity = usage?.identity, identity.providerID == nil || identity.providerID == payload.provider {
            profile = profiles?.resolve(provider: provider, identity: .init(
                email: identity.accountEmail,
                accountID: identity.accountID,
                organization: identity.accountOrganization,
                plan: identity.loginMethod,
                via: payload.source
            ))
        }

        return UsageObservation(
            provider: provider,
            account: profile?.account,
            workspace: profile?.workspace,
            machine: machine,
            source: .codexbar,
            confidence: policy.confidence(
                observedAt: observedAt,
                windows: reported,
                identityVerified: profile != nil && !hasConflict && isReliable(payload, provider: provider)
            ),
            observedAt: observedAt,
            windows: windows,
            resets: provider == .codex ? codexResets(usage, observedAt: observedAt, policy: policy) : nil,
            balances: balances(payload, observedAt: observedAt, policy: policy)
        )
    }

    /// Only confidence values known to describe a real measurement count.
    private static func isReliable(_ payload: Payload, provider: UsageProvider) -> Bool {
        switch payload.usage?.dataConfidence {
        case "exact", "percentOnly":
            return true
        case nil:
            // Most CodexBar sources never state a confidence. Codex OAuth and PAT do, and omit it
            // only when CodexBar could not decode every window.
            let source = payload.source?.lowercased() ?? ""
            return !(provider == .codex && (source.hasPrefix("oauth") || source.hasPrefix("pat")))
        default:
            return false
        }
    }

    /// A cached reading can carry both a timestamp and an age. The older of the two wins.
    private static func observationTime(_ payload: Payload, policy: FreshnessPolicy) -> Date? {
        guard let updatedAt = policy.plausible(payload.usage?.updatedAt) else { return nil }
        guard let age = payload.ageSeconds else { return updatedAt }
        guard age.isFinite, age >= 0 else { return nil }
        return min(updatedAt, policy.now.addingTimeInterval(-age))
    }

    private static func windows(_ usage: Usage, labels: Labels?) -> [UsageWindow] {
        var result: [UsageWindow] = []
        func add(_ window: Window?, scope: UsageScope?) {
            guard let window, let scope, window.isSyntheticPlaceholder != true,
                  UsageWindow.isValid(percent: window.usedPercent)
            else { return }
            result.append(UsageWindow(scope: scope, usedPercent: window.usedPercent, resetsAt: window.resetsAt))
        }

        for (window, label) in [(usage.primary, labels?.primary), (usage.secondary, labels?.secondary)] {
            // The label is a fallback for a missing duration only. An unfamiliar duration stays unknown.
            let scope = window?.windowMinutes == nil
                ? label.flatMap { UsageScope(rawValue: $0.lowercased()) }
                : UsageWindow.scope(minutes: window?.windowMinutes)
            add(window, scope: scope)
        }
        // The third slot is a model limit that also lasts a week. It must not pass for the weekly limit.
        add(usage.tertiary, scope: labels?.tertiary.flatMap(modelScope))
        for extra in usage.extraRateWindows ?? [] where extra.usageKnown != false {
            let prefix = "claude-weekly-scoped-"
            guard extra.id.hasPrefix(prefix) else { continue }
            add(extra.window, scope: modelScope(String(extra.id.dropFirst(prefix.count))))
        }
        return result
    }

    private static func modelScope(_ name: String) -> UsageScope? {
        let words = name.lowercased().split { !$0.isLetter }
        if words.contains("opus") { return .opus }
        if words.contains("fable") { return .fable }
        return nil
    }

    /// Side data is refreshed separately, so it must be at least as recent as the record's timestamp
    /// and must not come from the future.
    private static func isCurrent(_ date: Date?, observedAt: Date?, policy: FreshnessPolicy) -> Bool {
        guard let date = policy.plausible(date), let observedAt else { return false }
        return date >= observedAt.addingTimeInterval(-FreshnessPolicy.clockSkew)
    }

    private static func balances(
        _ payload: Payload, observedAt: Date?, policy: FreshnessPolicy
    ) -> [UsageBalance]? {
        var result: [UsageBalance] = []
        if let credits = payload.credits, credits.balanceReadSucceeded != false, credits.remaining.isFinite,
           isCurrent(credits.updatedAt, observedAt: observedAt, policy: policy) {
            result.append(UsageBalance(kind: .usage, amount: credits.remaining, unit: "credits"))
        }
        if let cost = payload.usage?.providerCost, let balance = cost.balance, balance.isFinite,
           isCurrent(cost.updatedAt, observedAt: observedAt, policy: policy), UsageBalance.isValid(unit: cost.currencyCode) {
            result.append(UsageBalance(kind: .usage, amount: balance, unit: cost.currencyCode))
        }
        return result.isEmpty ? nil : result
    }

    /// Codex reset credits restore every plan limit. Claude resets work differently and are never read as such.
    private static func codexResets(_ usage: Usage?, observedAt: Date?, policy: FreshnessPolicy) -> [UsageReset]? {
        guard let inventory = usage?.codexResetCredits, let credits = inventory.credits,
              isCurrent(inventory.updatedAt, observedAt: observedAt, policy: policy)
        else { return nil }
        let available = credits.filter { $0.status == "available" }
        // A count that disagrees with the list means some credits are not described.
        guard available.count == inventory.availableCount else { return nil }
        let usable = available.filter { ($0.expires_at ?? .distantFuture) > policy.now }
        return Dictionary(grouping: usable, by: \.expires_at)
            .map { UsageReset(scope: .full, count: $0.value.count, expiresAt: $0.key) }
            .sorted { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
    }
}

extension UsageBalance {
    /// Units are short tokens such as `credits` or `USD`, never free text.
    static func isValid(unit: String) -> Bool {
        (1...16).contains(unit.utf8.count) && unit.utf8.allSatisfy { byte in
            (65...90).contains(byte) || (97...122).contains(byte)
        }
    }
}
