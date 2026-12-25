import Foundation

/// A strict subset of the version 1 export for consumers that cannot handle missing details.
/// One unusable record fails the whole export, so nothing disappears silently.
enum UsageTransport {
    static let units: Set<String> = ["credits", "acu", "usd"]
    static let maximumAmount = 1e9
    static let resetCounts = 0...1000
    static let maximumGrants = 32

    static func records(from observations: [UsageObservation]) throws -> [UsageObservation] {
        try observations.enumerated().map { try record(from: $1, number: $0 + 1) }
    }

    private static func record(from observation: UsageObservation, number: Int) throws -> UsageObservation {
        func require(_ condition: Bool, _ reason: String) throws {
            guard condition else { throw UsageError.notTransportable(record: number, reason: reason) }
        }
        func requireUnique(_ keys: [String], _ reason: String) throws {
            try require(Set(keys).count == keys.count, reason)
        }

        try require(observation.account != nil, "account is unknown")
        try require(observation.workspace != nil, "workspace is unknown")
        try require(observation.machine != nil, "machine is unknown")
        try require(observation.observedAt != nil, "observedAt is unknown")
        try require(
            observation.windows != nil || observation.resets != nil || observation.balances != nil,
            "windows, resets, and balances are all unknown"
        )

        let windows = observation.windows ?? []
        try require(windows.allSatisfy { $0.resetsAt != nil }, "a window has no resetsAt")
        try require(windows.allSatisfy { (0...100).contains($0.usedPercent) }, "a usedPercent is outside 0 to 100")
        try requireUnique(windows.map(\.scope.rawValue), "a window scope is repeated")

        // Zero resets have nothing to expire. Leaving them out keeps the list complete.
        let resets = observation.resets?.filter { $0.count != 0 || $0.expiresAt != nil }
        try require((resets ?? []).allSatisfy { $0.expiresAt != nil }, "a reset has no expiresAt")
        try require((resets ?? []).allSatisfy { resetCounts.contains($0.count) }, "a reset count is outside 0 to 1000")
        try require((resets ?? []).count <= maximumGrants, "there are more than 32 reset grants")
        try requireUnique(
            // Compared as exported, because the export has whole seconds.
            (resets ?? []).map { "\($0.scope.rawValue) \($0.expiresAt.map(UsageJSON.string) ?? "")" },
            "a reset grant is repeated"
        )

        let balances = observation.balances?.map {
            UsageBalance(kind: $0.kind, amount: $0.amount, unit: $0.unit.lowercased())
        }
        try require((balances ?? []).allSatisfy { units.contains($0.unit) }, "a balance unit is not credits, acu, or usd")
        try require(
            (balances ?? []).allSatisfy { $0.amount.isFinite && abs($0.amount) <= maximumAmount },
            "a balance amount is beyond 1000000000"
        )
        try requireUnique((balances ?? []).map { "\($0.kind.rawValue) \($0.unit)" }, "a balance is repeated")

        var result = observation
        result.resets = resets
        result.balances = balances
        return result
    }
}
