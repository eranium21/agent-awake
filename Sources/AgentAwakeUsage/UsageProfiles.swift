import Foundation

/// A private local file mapping source identities to opaque aliases. Only the aliases are exported.
struct UsageProfiles: Decodable {
    struct Match: Decodable {
        var email: String?
        var accountID: String?
        var organization: String?
        var plan: String?
        /// CodexBar's `source` label, such as `web` or `oauth`. It narrows a match but proves nothing.
        var via: String?
    }

    struct Profile: Decodable {
        var provider: UsageProvider
        var account: String
        var workspace: String?
        var match: Match
    }

    var version: Int
    var profiles: [Profile]

    static func load(_ data: Data) throws -> UsageProfiles {
        guard let file = try? JSONDecoder().decode(UsageProfiles.self, from: data), file.version == 1 else {
            throw UsageError.invalidInput("profiles")
        }
        for profile in file.profiles {
            try Alias.validate(profile.account, field: "account")
            try Alias.validate(profile.workspace, field: "workspace")
            let match = profile.match
            guard match.email != nil || match.accountID != nil else {
                throw UsageError.arguments("Each profile must match an email or accountID.")
            }
            // One email can own a Team and a personal workspace, so an email alone cannot name either.
            guard profile.workspace == nil
                || match.accountID != nil || match.organization != nil || match.plan != nil
            else {
                throw UsageError.arguments("A profile with a workspace must also match an organization, plan, or accountID.")
            }
        }
        return file
    }

    /// Returns a profile only when exactly one fits. Several candidates are ambiguous, not a best guess.
    func resolve(provider: UsageProvider, identity: Match) -> Profile? {
        let candidates = profiles.filter { $0.provider == provider && $0.match.accepts(identity) }
        return candidates.count == 1 ? candidates[0] : nil
    }
}

extension UsageProfiles.Match {
    /// Every field the profile names must be reported by the source and equal.
    func accepts(_ identity: Self) -> Bool {
        func fits(_ expected: String?, _ actual: String?) -> Bool {
            guard let expected else { return true }
            guard let actual else { return false }
            return Self.normalize(expected) == Self.normalize(actual)
        }
        return fits(email, identity.email)
            && fits(accountID, identity.accountID)
            && fits(organization, identity.organization)
            && fits(plan, identity.plan)
            && fits(via, identity.via)
    }

    private static func normalize(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
