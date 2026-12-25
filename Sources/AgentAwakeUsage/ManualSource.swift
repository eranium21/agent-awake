import Foundation

/// Reads a hand-written observation. It uses the export's field names and is never verified.
enum ManualSource {
    private struct Entry: Decodable {
        struct Window: Decodable {
            var scope: UsageScope
            var usedPercent: Double?
            var remainingPercent: Double?
            var resetsAt: Date?
        }
        var version: Int
        var provider: UsageProvider
        var account: String?
        var workspace: String?
        var machine: String?
        var observedAt: Date?
        var windows: [Window]?
        var resets: [UsageReset]?
        var balances: [UsageBalance]?
    }

    static func observation(from data: Data, policy: FreshnessPolicy) throws -> UsageObservation {
        guard let entry = try? UsageJSON.decoder().decode(Entry.self, from: data), entry.version == 1 else {
            throw UsageError.invalidInput("manual")
        }
        try Alias.validate(entry.account, field: "account")
        try Alias.validate(entry.workspace, field: "workspace")
        try Alias.validate(entry.machine, field: "machine")

        let windows = try entry.windows?.map { window -> UsageWindow in
            let used: Double
            switch (window.usedPercent, window.remainingPercent) {
            case (let value?, nil): used = value
            case (nil, let value?): used = 100 - value
            default: throw UsageError.arguments("Each manual window needs either usedPercent or remainingPercent.")
            }
            guard UsageWindow.isValid(percent: used) else { throw UsageError.invalidInput("manual") }
            return UsageWindow(scope: window.scope, usedPercent: used, resetsAt: window.resetsAt)
        }
        guard Set((windows ?? []).map(\.scope)).count == (windows ?? []).count,
              (entry.resets ?? []).allSatisfy({ $0.count >= 0 }),
              (entry.balances ?? []).allSatisfy({ $0.amount.isFinite && UsageBalance.isValid(unit: $0.unit) })
        else { throw UsageError.invalidInput("manual") }

        let observedAt = policy.plausible(entry.observedAt)
        // An expired reset can no longer be used, so its count is not current.
        let resets = entry.resets?.filter { ($0.expiresAt ?? .distantFuture) > policy.now }
        return UsageObservation(
            provider: entry.provider, account: entry.account, workspace: entry.workspace, machine: entry.machine,
            source: .manual,
            confidence: policy.confidence(observedAt: observedAt, windows: windows ?? [], identityVerified: false),
            observedAt: observedAt, windows: windows, resets: resets?.isEmpty == true && entry.resets?.isEmpty == false ? nil : resets,
            balances: entry.balances
        )
    }
}
