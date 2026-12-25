import Foundation

/// Native files do not say which account they belong to, so these readings are never verified.
struct AssertedAliases {
    var account: String?
    var workspace: String?
    var machine: String?
}

/// Reads the JSON that Claude Code passes to a status line command.
enum ClaudeStatusLineSource {
    private struct Payload: Decodable {
        struct Limits: Decodable {
            var five_hour: Window?
            var seven_day: Window?
        }
        struct Window: Decodable {
            var used_percentage: Double?
            var resets_at: Double?
        }
        var rate_limits: Limits?
    }

    static func observation(
        from data: Data, aliases: AssertedAliases, policy: FreshnessPolicy
    ) throws -> UsageObservation {
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data) else {
            throw UsageError.invalidInput("Claude status line")
        }
        let slots: [(UsageScope, Payload.Window?)] = [
            (.session, payload.rate_limits?.five_hour), (.weekly, payload.rate_limits?.seven_day)
        ]
        let windows = slots.compactMap { scope, window -> UsageWindow? in
            guard let used = window?.used_percentage, UsageWindow.isValid(percent: used) else { return nil }
            return UsageWindow(
                scope: scope, usedPercent: used, resetsAt: window?.resets_at.map(Date.init(timeIntervalSince1970:))
            )
        }
        // The payload has no measurement time. Substituting the current time would invent freshness.
        return UsageObservation(
            provider: .claude, account: aliases.account, workspace: aliases.workspace, machine: aliases.machine,
            source: .native,
            confidence: policy.confidence(observedAt: nil, windows: windows, identityVerified: false),
            observedAt: nil, windows: windows
        )
    }
}

/// Reads rate limits from one Codex session file. Only `token_count` lines are decoded.
enum CodexRolloutSource {
    private struct Line: Decodable {
        struct Payload: Decodable {
            var type: String
            var rate_limits: Limits?
        }
        struct Limits: Decodable {
            var limit_id: String?
            var primary: Window?
            var secondary: Window?
            var credits: Credits?
        }
        struct Window: Decodable {
            var used_percent: Double
            var window_minutes: Int?
            var resets_at: Double?
        }
        struct Credits: Decodable {
            var unlimited: Bool?
            var balance: String?
        }
        var timestamp: Date?
        var type: String
        var payload: Payload
    }

    static func observation(
        from data: Data, aliases: AssertedAliases, policy: FreshnessPolicy
    ) throws -> UsageObservation {
        guard let (timestamp, limits) = latestLimits(in: data) else { throw UsageError.noObservation }
        let observedAt = policy.plausible(timestamp)
        let windows = [limits.primary, limits.secondary].compactMap { window -> UsageWindow? in
            guard let window, let scope = UsageWindow.scope(minutes: window.window_minutes),
                  UsageWindow.isValid(percent: window.used_percent)
            else { return nil }
            return UsageWindow(
                scope: scope, usedPercent: window.used_percent,
                resetsAt: window.resets_at.map(Date.init(timeIntervalSince1970:))
            )
        }
        var balances: [UsageBalance]?
        if let credits = limits.credits, credits.unlimited != true,
           let amount = credits.balance.flatMap(Double.init), amount.isFinite {
            balances = [UsageBalance(kind: .usage, amount: amount, unit: "credits")]
        }
        let resolved = UsageWindow.resolvingConflicts(windows)
        return UsageObservation(
            provider: .codex, account: aliases.account, workspace: aliases.workspace, machine: aliases.machine,
            source: .native,
            confidence: policy.confidence(observedAt: observedAt, windows: resolved, identityVerified: false),
            observedAt: observedAt, windows: resolved, balances: balances
        )
    }

    /// Walks backwards, so long sessions stop at the newest usable event.
    private static func latestLimits(in data: Data) -> (Date?, Line.Limits)? {
        let decoder = UsageJSON.decoder()
        let marker = Data("\"token_count\"".utf8)
        var end = data.endIndex
        while end > data.startIndex {
            let newline = data[..<end].lastIndex(of: 0x0A)
            let line = data[(newline.map { $0 + 1 } ?? data.startIndex)..<end]
            if line.range(of: marker) != nil,
               let event = try? decoder.decode(Line.self, from: line),
               event.type == "event_msg", event.payload.type == "token_count",
               let limits = event.payload.rate_limits,
               // Other limit IDs describe model-specific pools, not the plan.
               limits.limit_id == nil || limits.limit_id == "codex" {
                return (event.timestamp, limits)
            }
            end = newline ?? data.startIndex
        }
        return nil
    }
}
