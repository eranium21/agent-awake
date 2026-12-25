import Foundation

public enum UsageProvider: String, Codable, Sendable {
    case claude, codex
}

public enum UsageSource: String, Codable, Sendable {
    case native, codexbar, manual
}

public enum UsageConfidence: String, Codable, Sendable {
    /// The source reported an identity matching exactly one profile, and the reading is recent.
    case verified
    /// Identity or observation time could not be established.
    case unverified
    /// The reading is too old, or one of its windows has already reset.
    case stale
}

public enum UsageScope: String, Codable, Sendable, CaseIterable {
    case session, weekly, opus, fable, full
}

public enum BalanceKind: String, Codable, Sendable {
    case usage, promo, ondemand
}

public struct UsageWindow: Codable, Equatable, Sendable {
    public var scope: UsageScope
    public var usedPercent: Double
    public var resetsAt: Date?
}

public struct UsageReset: Codable, Equatable, Sendable {
    public var scope: UsageScope
    public var count: Int
    public var expiresAt: Date?
}

public struct UsageBalance: Codable, Equatable, Sendable {
    public var kind: BalanceKind
    public var amount: Double
    public var unit: String
}

/// One version 1 export record. Optional fields are omitted when unknown, never defaulted.
public struct UsageObservation: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version = UsageObservation.currentVersion
    public var provider: UsageProvider
    public var account: String?
    public var workspace: String?
    public var machine: String?
    public var source: UsageSource
    public var confidence: UsageConfidence
    /// When the source measured the values. This is never the collection time.
    public var observedAt: Date?
    /// Omitted when unknown. An empty array means the source is known to have no limits.
    public var windows: [UsageWindow]?
    /// Every usable reset. An empty array means there are none.
    public var resets: [UsageReset]?
    public var balances: [UsageBalance]?
}

public enum UsageError: Error, Equatable, CustomStringConvertible {
    case arguments(String)
    case unreadableInput
    case invalidInput(String)
    case invalidAlias(field: String)
    case noObservation
    case notTransportable(record: Int, reason: String)

    // Messages never include input values or paths: they could contain private data.
    public var description: String {
        switch self {
        case .arguments(let message):
            return message
        case .unreadableInput:
            return "Could not read an input file."
        case .invalidInput(let kind):
            return "The \(kind) input is not in a supported format."
        case .invalidAlias(let field):
            return "Invalid \(field) alias: use 1-24 lowercase letters, digits, or hyphens, starting with a letter or digit, and nothing that looks like a credential."
        case .noObservation:
            return "The input contains no Claude or Codex usage observation."
        case .notTransportable(let record, let reason):
            return "Record \(record) cannot be exported as transport: \(reason). Nothing was exported."
        }
    }
}

enum Alias {
    /// Keeps emails, paths, display names, and UUIDs out of the export.
    static func validate(_ value: String?, field: String) throws {
        guard let value else { return }
        let isValid = (1...24).contains(value.utf8.count)
            && value.utf8.first != UInt8(ascii: "-")
            && value.utf8.allSatisfy { byte in
                (97...122).contains(byte) || (48...57).contains(byte) || byte == 45
            }
        guard isValid, !looksLikeCredential(value) else { throw UsageError.invalidAlias(field: field) }
    }

    /// Catches a key pasted by mistake: a known prefix, or a long unbroken mix of letters and digits.
    private static func looksLikeCredential(_ value: String) -> Bool {
        let prefixes = ["sk-", "pk-", "rk-", "xox", "ghp-", "github-pat", "glpat-", "akia", "aiza", "eyj"]
        return prefixes.contains { value.hasPrefix($0) }
            || value.split(separator: "-").contains { part in
                part.count >= 16 && part.contains(where: \.isNumber) && part.contains(where: \.isLetter)
            }
    }
}

/// Decides how far a reading can be trusted at collection time.
struct FreshnessPolicy {
    static let clockSkew: TimeInterval = 60

    var now: Date
    var maxAge: TimeInterval

    /// A timestamp from the future is wrong, so it counts as unknown.
    func plausible(_ date: Date?) -> Date? {
        guard let date, date <= now.addingTimeInterval(Self.clockSkew) else { return nil }
        return date
    }

    func confidence(observedAt: Date?, windows: [UsageWindow], identityVerified: Bool) -> UsageConfidence {
        if windows.contains(where: { ($0.resetsAt ?? .distantFuture) <= now }) { return .stale }
        guard let observedAt else { return .unverified }
        if now.timeIntervalSince(observedAt) > maxAge { return .stale }
        return identityVerified ? .verified : .unverified
    }
}

enum UsageJSON {
    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            guard let date = parseDate(text) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid ISO 8601 date")
            }
            return date
        }
        return decoder
    }

    static func parseDate(_ text: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text))
            ?? (try? Date.ISO8601FormatStyle().parse(text))
    }

    static func string(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle())
    }

    /// JSON Lines: one compact object per observation, so a single record is also a plain JSON document.
    static func export(_ observations: [UsageObservation]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try observations
            .map { String(decoding: try encoder.encode($0), as: UTF8.self) }
            .joined(separator: "\n")
    }
}

extension UsageWindow {
    /// Rejects impossible percentages. Values above 100 are legal: providers report overage that way.
    static func isValid(percent: Double) -> Bool {
        percent.isFinite && percent >= 0
    }

    /// Scope follows the reported duration, never the position, so a lone weekly window stays weekly.
    static func scope(minutes: Int?) -> UsageScope? {
        switch minutes {
        case 300: return .session
        case 10_080: return .weekly
        default: return nil
        }
    }

    /// Collapses identical windows and drops a scope whose readings contradict each other.
    /// No remaining window means unknown, because the source did not say that there are none.
    static func resolvingConflicts(_ windows: [UsageWindow]) -> (windows: [UsageWindow]?, hasConflict: Bool) {
        var hasConflict = false
        let resolved = UsageScope.allCases.compactMap { scope -> UsageWindow? in
            let matches = windows.filter { $0.scope == scope }
            guard let first = matches.first else { return nil }
            guard matches.allSatisfy({ $0 == first }) else {
                hasConflict = true
                return nil
            }
            return first
        }
        return (resolved.isEmpty ? nil : resolved, hasConflict)
    }
}
