import Foundation
import Testing
@testable import AgentAwakeUsage

// Every identity, value, and date below is synthetic.
private let now = UsageJSON.parseDate("2030-01-01T12:00:00Z")!
private let future = "2030-01-03T00:00:00Z"

private func run(_ arguments: [String], files: [String: String]) throws -> String {
    try UsageCommand.run(arguments: arguments, now: now) { path in
        guard let text = files[path] else { throw UsageError.unreadableInput }
        return Data(text.utf8)
    }
}

private func observe(_ source: String, _ input: String, profiles: String? = nil, _ extra: [String] = [])
    throws -> [UsageObservation] {
    var arguments = [source, "--input", "in"] + extra
    if profiles != nil { arguments += ["--profiles", "profiles"] }
    let output = try run(arguments, files: ["in": input, "profiles": profiles ?? ""])
    return try output.split(separator: "\n").map {
        try UsageJSON.decoder().decode(UsageObservation.self, from: Data($0.utf8))
    }
}

private func codexBar(
    provider: String = "claude", source: String = "web", organization: String? = "Example Team",
    plan: String? = nil, updatedAt: String = "2030-01-01T11:58:00Z",
    windows: String = #""primary":{"usedPercent":28,"windowMinutes":300,"resetsAt":"2030-01-03T00:00:00Z"}"#,
    usageExtra: String = "", extra: String = ""
) -> String {
    let organizationField = organization.map { #","accountOrganization":"\#($0)""# } ?? ""
    let planField = plan.map { #","loginMethod":"\#($0)""# } ?? ""
    return """
    {"provider":"\(provider)","source":"\(source)","usage":{\(windows),"updatedAt":"\(updatedAt)",
    "identity":{"providerID":"\(provider)","accountEmail":"person@example.com"\(organizationField)\(planField)}\(usageExtra)}\(extra)}
    """
}

private let profiles = """
{"version":1,"profiles":[
{"provider":"claude","account":"account-a","workspace":"workspace-team",
 "match":{"email":"Person@example.com","organization":"Example Team"}},
{"provider":"claude","account":"account-a","workspace":"workspace-personal",
 "match":{"email":"person@example.com","plan":"Example Personal"}},
{"provider":"codex","account":"account-b","match":{"email":"person@example.com"}}
]}
"""

@Suite struct CodexBarTests {
    @Test func teamAndPersonalLoginsOnOneMachineStayDistinct() throws {
        let team = codexBar()
        let personal = codexBar(source: "oauth", organization: nil, plan: "Example Personal")
        let result = try observe("codexbar", "[\(team),\(personal)]", profiles: profiles, ["--machine", "machine-a"])
        #expect(result.map(\.workspace) == ["workspace-team", "workspace-personal"])
        #expect(result.allSatisfy { $0.confidence == .verified && $0.machine == "machine-a" })
    }

    @Test func ambiguousOrUnmatchedIdentityIsUnknown() throws {
        let ambiguous = codexBar(plan: "Example Personal")
        let unmatched = codexBar(organization: "Another Team")
        let result = try observe("codexbar", "[\(ambiguous),\(unmatched)]", profiles: profiles)
        #expect(result.count == 2)
        #expect(result.allSatisfy { $0.account == nil && $0.workspace == nil && $0.confidence == .unverified })
        #expect(try observe("codexbar", codexBar())[0].confidence == .unverified)
    }

    @Test(arguments: [
        (codexBar(updatedAt: "2030-01-01T11:44:59Z"), UsageConfidence.stale),
        (codexBar(updatedAt: "2030-01-01T11:45:00Z"), .verified),
        (codexBar(extra: #","ageSeconds":3600"#), .stale),
        (codexBar(windows: #""primary":{"usedPercent":28,"windowMinutes":300,"resetsAt":"2030-01-01T12:00:00Z"}"#), .stale),
        (codexBar(usageExtra: #","dataConfidence":"estimated""#), .unverified)
    ])
    func staleOrEstimatedReadingsAreNotVerified(input: String, expected: UsageConfidence) throws {
        #expect(try observe("codexbar", input, profiles: profiles)[0].confidence == expected)
    }

    @Test func futureTimestampIsUnknown() throws {
        let result = try observe("codexbar", codexBar(updatedAt: "2030-01-01T12:05:00Z"), profiles: profiles)[0]
        #expect(result.observedAt == nil)
        #expect(result.confidence == .unverified)
    }

    @Test func loneWeeklyWindowIsWeekly() throws {
        let input = codexBar(
            provider: "codex",
            windows: #""primary":{"usedPercent":40,"windowMinutes":10080},"secondary":null,"tertiary":null"#
        )
        #expect(try observe("codexbar", input, profiles: profiles)[0].windows
            == [UsageWindow(scope: .weekly, usedPercent: 40)])
        #expect(try run(["codexbar", "--input", "in", "--format", "text"], files: ["in": input])
            .contains("Weekly: 40% used, 60% left"))
    }

    @Test func modelLimitsNeverPassForTheWeeklyLimit() throws {
        let input = codexBar(
            windows: #""primary":null,"tertiary":{"usedPercent":90,"windowMinutes":10080}"#,
            usageExtra: """
            ,"extraRateWindows":[
            {"id":"claude-weekly-scoped-fable","title":"Fable only","window":{"usedPercent":5,"windowMinutes":10080}},
            {"id":"claude-weekly-scoped-opus","title":"Opus only","usageKnown":false,"window":{"usedPercent":0}},
            {"id":"claude-routines","title":"Daily Routines","window":{"usedPercent":7,"windowMinutes":10080}}]
            """,
            extra: #","rateWindowLabels":{"tertiary":"Sonnet"}"#
        )
        #expect(try observe("codexbar", input)[0].windows == [UsageWindow(scope: .fable, usedPercent: 5)])
    }

    @Test func conflictingAndPlaceholderWindowsAreUnknown() throws {
        let conflict = codexBar(windows: """
        "primary":{"usedPercent":10,"windowMinutes":10080},"secondary":{"usedPercent":20,"windowMinutes":10080}
        """)
        let placeholder = codexBar(
            windows: #""primary":{"usedPercent":0,"windowMinutes":300,"isSyntheticPlaceholder":true}"#
        )
        let unfamiliar = codexBar(
            windows: #""primary":{"usedPercent":3,"windowMinutes":60}"#,
            extra: #","rateWindowLabels":{"primary":"Session"}"#
        )
        for input in [conflict, placeholder, unfamiliar] {
            #expect(try observe("codexbar", input)[0].windows == nil)
        }
    }

    @Test func unknownBalanceDiffersFromZero() throws {
        func balances(_ credits: String) throws -> [UsageBalance]? {
            try observe("codexbar", codexBar(provider: "codex", extra: credits))[0].balances
        }
        #expect(try balances("") == nil)
        #expect(try balances(#","credits":{"remaining":0,"updatedAt":"2030-01-01T11:58:00Z"}"#)
            == [UsageBalance(kind: .usage, amount: 0, unit: "credits")])
        #expect(try balances(
            #","credits":{"remaining":0,"balanceReadSucceeded":false,"updatedAt":"2030-01-01T11:58:00Z"}"#
        ) == nil)
        #expect(try balances(#","credits":{"remaining":9,"updatedAt":"2030-01-01T10:00:00Z"}"#) == nil)
    }

    @Test func prepaidBalanceKeepsItsCurrency() throws {
        let input = codexBar(usageExtra: """
        ,"providerCost":{"used":0,"limit":0,"currencyCode":"USD","balance":12.5,"updatedAt":"2030-01-01T11:58:00Z"}
        """)
        #expect(try observe("codexbar", input)[0].balances
            == [UsageBalance(kind: .usage, amount: 12.5, unit: "USD")])
    }

    private func resets(
        provider: String = "codex", _ credits: String, count: Int, updatedAt: String = "2030-01-01T11:58:00Z"
    ) throws -> [UsageReset]? {
        try observe("codexbar", codexBar(
            provider: provider,
            usageExtra: """
            ,"codexResetCredits":{"credits":[\(credits)],"availableCount":\(count),"updatedAt":"\(updatedAt)"}
            """,
            extra: #","resetCredits":{"available":\#(count),"nextExpiresAt":"2030-01-03T00:00:00Z"}"#
        ))[0].resets
    }
    private let grant = #"{"status":"available","expires_at":"2030-01-03T00:00:00Z"}"#
    private let laterGrant = #"{"status":"available","expires_at":"2030-01-09T00:00:00Z"}"#

    @Test func codexResetsKeepEachGrantsOwnExpiry() throws {
        let redeemed = #"{"status":"redeemed","expires_at":"2030-01-03T00:00:00Z"}"#
        #expect(try resets("\(laterGrant),\(grant),\(redeemed),\(grant)", count: 3) == [
            UsageReset(scope: .full, count: 2, expiresAt: UsageJSON.parseDate(future)),
            UsageReset(scope: .full, count: 1, expiresAt: UsageJSON.parseDate("2030-01-09T00:00:00Z"))
        ])
        #expect(try resets("", count: 0) == [])
    }

    @Test func incompleteOldOrFutureResetInventoryIsUnknown() throws {
        #expect(try resets(grant, count: 2) == nil)
        #expect(try resets(grant, count: 1, updatedAt: "2030-01-01T10:00:00Z") == nil)
        #expect(try resets(grant, count: 1, updatedAt: "2030-01-01T12:05:00Z") == nil)
    }

    @Test func claudeResetIsNeverACodexFullReset() throws {
        #expect(try resets(provider: "claude", grant, count: 1) == nil)
    }

    @Test(arguments: ["unavailable", "unknown", "estimated", "", "synthetic-new-value"])
    func unrecognizedDataConfidenceIsNotVerified(value: String) throws {
        let input = codexBar(usageExtra: #","dataConfidence":"\#(value)""#)
        #expect(try observe("codexbar", input, profiles: profiles)[0].confidence == .unverified)
    }

    @Test(arguments: [("oauth", UsageConfidence.unverified), ("pat", .unverified), ("codex-cli", .verified)])
    func codexOAuthWithoutDataConfidenceIsNotVerified(source: String, expected: UsageConfidence) throws {
        let silent = codexBar(provider: "codex", source: source)
        #expect(try observe("codexbar", silent, profiles: profiles)[0].confidence == expected)
        let stated = codexBar(provider: "codex", source: source, usageExtra: #","dataConfidence":"exact""#)
        #expect(try observe("codexbar", stated, profiles: profiles)[0].confidence == .verified)
    }

    @Test func contradictoryWindowsAreNotVerified() throws {
        func windows(_ second: Int) -> String {
            """
            "primary":{"usedPercent":10,"windowMinutes":10080},"secondary":{"usedPercent":\(second),"windowMinutes":10080}
            """
        }
        let conflict = try observe("codexbar", codexBar(windows: windows(20)), profiles: profiles)[0]
        #expect(conflict.confidence == .unverified)
        #expect(conflict.windows == nil)
        let agreement = try observe("codexbar", codexBar(windows: windows(10)), profiles: profiles)[0]
        #expect(agreement.confidence == .verified)
        #expect(agreement.windows == [UsageWindow(scope: .weekly, usedPercent: 10)])
    }

    @Test func futureDatedBalancesAreUnknown() throws {
        let credits = codexBar(
            provider: "codex", extra: #","credits":{"remaining":9,"updatedAt":"2030-01-01T12:05:00Z"}"#
        )
        let prepaid = codexBar(usageExtra: """
        ,"providerCost":{"currencyCode":"USD","balance":12.5,"updatedAt":"2030-01-01T12:05:00Z"}
        """)
        #expect(try observe("codexbar", credits)[0].balances == nil)
        #expect(try observe("codexbar", prepaid)[0].balances == nil)
    }

    private func load(_ profiles: String...) throws {
        let entries = profiles.map { #"{"provider":"claude",\#($0)}"# }.joined(separator: ",")
        _ = try UsageProfiles.load(Data(#"{"version":1,"profiles":[\#(entries)]}"#.utf8))
    }

    @Test(arguments: ["email", "accountID", "organization", "plan", "via"])
    func blankMatchFieldsAreRejected(field: String) {
        for blank in ["", "  "] {
            var match = ["email": "person@example.com", "accountID": "synthetic"]
            match[field] = blank
            let json = String(decoding: try! JSONEncoder().encode(match), as: UTF8.self)
            #expect(throws: UsageError.arguments("Profile match fields must not be blank.")) {
                try load(#""account":"a","match":\#(json)"#)
            }
        }
    }

    @Test func workspaceAliasesMustBeUnambiguous() throws {
        func profile(_ account: String, _ workspace: String, _ match: String) -> String {
            #""account":"\#(account)","workspace":"\#(workspace)","match":{"email":"\#(account)@example.com",\#(match)}"#
        }
        let one = #""organization":"Example One""#, two = #""organization":"Example Two""#
        #expect(throws: UsageError.self) { try load(profile("a", "team", one), profile("a", "team", two)) }
        #expect(throws: UsageError.self) { try load(profile("a", "team", one), profile("b", "team", two)) }
        #expect(throws: UsageError.self) {
            try load(profile("a", "home", #""plan":"Example""#), profile("b", "home", #""plan":"Example""#))
        }
        try load(profile("a", "team", one), profile("b", "team", one), profile("a", "home", two))
    }

    @Test func failedFetchIsExplicitlyUnknownAndOtherProvidersAreSkipped() throws {
        let failed = #"{"provider":"codex","source":"cli","usage":null,"error":{"code":1,"message":"synthetic"}}"#
        let result = try observe("codexbar", "[\(failed),\(codexBar(provider: "other"))]")
        #expect(result == [UsageObservation(
            provider: .codex, source: .codexbar, confidence: .unverified
        )])
        #expect(throws: UsageError.noObservation) { try observe("codexbar", codexBar(provider: "other")) }
    }

    @Test func profilesMustProveTheWorkspaceTheyName() {
        for match in [#"{"email":"person@example.com","via":"web"}"#, #"{"organization":"Example Team"}"#] {
            let file = """
            {"version":1,"profiles":[{"provider":"claude","account":"a","workspace":"w","match":\(match)}]}
            """
            #expect(throws: UsageError.self) { try observe("codexbar", codexBar(), profiles: file) }
        }
    }
}

@Suite struct NativeTests {
    @Test func claudeStatusLineHasNoObservationTime() throws {
        let input = """
        {"cwd":"/synthetic/private","session_id":"synthetic-session",
        "rate_limits":{"seven_day":{"used_percentage":41.5,"resets_at":1893628800}}}
        """
        let result = try observe("claude-statusline", input, ["--account", "account-a"])[0]
        #expect(result.observedAt == nil)
        #expect(result.confidence == .unverified)
        #expect(result.account == "account-a")
        #expect(result.windows == [
            UsageWindow(scope: .weekly, usedPercent: 41.5, resetsAt: UsageJSON.parseDate(future))
        ])
        #expect(try observe("claude-statusline", "{}")[0].windows == nil)
    }

    private func event(_ time: String, used: Int, limit: String = "codex") -> String {
        """
        {"timestamp":"\(time)","type":"event_msg","payload":{"type":"token_count","rate_limits":\
        {"limit_id":"\(limit)","primary":{"used_percent":\(used),"window_minutes":10080,"resets_at":1893628800},\
        "secondary":null,"credits":{"has_credits":false,"unlimited":false,"balance":"0"}}}}
        """
    }

    @Test func codexRolloutUsesTheNewestPlanLimits() throws {
        let input = [
            event("2030-01-01T11:50:00.000Z", used: 10),
            event("2030-01-01T11:55:00.250Z", used: 20),
            event("2030-01-01T11:56:00.000Z", used: 99, limit: "synthetic-model-pool"),
            #"{"timestamp":"2030-01-01T11:57:00Z","type":"response_item","payload":{"type":"message","text":"\"token_count\" secret"}}"#,
            #"{"timestamp":"2030-01-01T11:58:00Z","type":"event_msg","payload":{"type":"token_count","rate"#
        ].joined(separator: "\n")
        let result = try observe("codex-rollout", input)[0]
        #expect(result.windows?.map(\.usedPercent) == [20])
        #expect(result.windows?.map(\.scope) == [.weekly])
        #expect(result.observedAt == UsageJSON.parseDate("2030-01-01T11:55:00Z"))
        #expect(result.confidence == .unverified)
        #expect(result.balances == [UsageBalance(kind: .usage, amount: 0, unit: "credits")])
    }

    @Test func oldOrEmptyCodexRolloutIsNotFresh() throws {
        #expect(try observe("codex-rollout", event("2030-01-01T09:00:00Z", used: 1) + "\n")[0].confidence == .stale)
        #expect(throws: UsageError.noObservation) { try observe("codex-rollout", "") }
    }
}

@Suite struct ManualAndExportTests {
    @Test func manualAcceptsRemainingPercentAndIsNeverVerified() throws {
        let input = """
        {"version":1,"provider":"claude","account":"account-b","observedAt":"2030-01-01T11:59:00Z",
        "source":"codexbar","confidence":"verified",
        "windows":[{"scope":"fable","remainingPercent":75},{"scope":"opus","usedPercent":10}],
        "resets":[{"scope":"weekly","count":1,"expiresAt":"2030-01-03T00:00:00Z"},
        {"scope":"full","count":1,"expiresAt":"2029-12-31T00:00:00Z"}],
        "balances":[{"kind":"promo","amount":5,"unit":"USD"},{"kind":"ondemand","amount":0,"unit":"USD"}]}
        """
        let result = try observe("manual", input)[0]
        #expect(result.source == .manual)
        #expect(result.confidence == .unverified)
        #expect(result.windows?.map(\.usedPercent) == [25, 10])
        #expect(result.resets?.map(\.scope) == [.weekly])
        #expect(result.balances?.map(\.amount) == [5, 0])
    }

    @Test(arguments: [
        #""windows":[{"scope":"weekly","usedPercent":1,"remainingPercent":99}]"#,
        #""windows":[{"scope":"weekly"}]"#,
        #""windows":[{"scope":"weekly","usedPercent":1},{"scope":"weekly","usedPercent":2}]"#,
        #""windows":[{"scope":"monthly","usedPercent":1}]"#,
        #""windows":[{"scope":"weekly","usedPercent":-1}]"#,
        #""account":"person@example.com""#,
        #""balances":[{"kind":"usage","amount":1,"unit":"free text here"}]"#
    ])
    func invalidManualInputIsRejected(field: String) {
        #expect(throws: UsageError.self) { try observe("manual", #"{"version":1,"provider":"claude",\#(field)}"#) }
    }

    @Test func exportMatchesTheContractExactly() throws {
        let input = codexBar(
            provider: "codex",
            windows: #""primary":{"usedPercent":40,"windowMinutes":10080,"resetsAt":"2030-01-03T00:00:00Z"}"#,
            extra: #","credits":{"remaining":0,"updatedAt":"2030-01-01T11:58:00Z"}"#
        )
        let output = try run(
            ["codexbar", "--input", "in", "--profiles", "p", "--machine", "machine-a"],
            files: ["in": input, "p": profiles]
        )
        #expect(output == """
        {"account":"account-b","balances":[{"amount":0,"kind":"usage","unit":"credits"}],"confidence":"verified",\
        "machine":"machine-a","observedAt":"2030-01-01T11:58:00Z","provider":"codex","source":"codexbar",\
        "version":1,"windows":[{"resetsAt":"2030-01-03T00:00:00Z","scope":"weekly","usedPercent":40}]}
        """)
    }

    @Test func privateSourceValuesNeverReachOutputOrErrors() throws {
        let secrets = ["person@example.com", "Example Team", "synthetic private"]
        let input = codexBar(extra: #","diagnostic":"synthetic private""#)
        for format in ["json", "text"] {
            let output = try run(
                ["codexbar", "--input", "in", "--profiles", "p", "--format", format],
                files: ["in": input, "p": profiles]
            )
            #expect(secrets.allSatisfy { !output.contains($0) })
        }
        for alias in ["person@example.com", "/synthetic/path", "Name", "-a", "", "00000000-0000-0000-0000-000000000000"] {
            let error = #expect(throws: UsageError.self) {
                try observe("claude-statusline", "{}", ["--account", alias])
            }
            #expect(error == .invalidAlias(field: "account"))
        }
    }

    @Test func textSeparatesObservationAndCollectionAndNamesUnknowns() throws {
        let known = try run(["codexbar", "--input", "in", "--format", "text"], files: ["in": codexBar()])
        #expect(known.contains("Observed: 2030-01-01T11:58:00Z\nCollected: 2030-01-01T12:00:00Z"))
        #expect(known.contains("Source: codexbar\nConfidence: unverified"))
        let unknown = try run(["claude-statusline", "--input", "in", "--format", "text"], files: ["in": "{}"])
        #expect(unknown.contains("Observed: unknown"))
        #expect(unknown.contains("Limits: unknown"))
        #expect(unknown.contains("Balance: unknown"))
    }

    @Test func nothingIsReadWithoutAnExplicitInput() {
        for arguments in [["codexbar"], ["guess"], ["manual", "--profiles", "p", "--input", "in"],
                          ["manual", "--input"], ["manual", "--input", "in", "--max-age", "0"]] {
            #expect(throws: UsageError.self) {
                try UsageCommand.run(arguments: arguments, now: now) { _ in
                    Issue.record("No file may be read")
                    return Data()
                }
            }
        }
    }
}

@Suite struct TransportTests {
    private let window = #"{"scope":"weekly","usedPercent":40,"resetsAt":"2030-01-03T00:00:00Z"}"#

    private func record(
        aliases: [String] = ["account", "workspace", "machine"],
        observedAt: String? = "2030-01-01T11:58:00Z", windows: String? = nil, _ extra: String = ""
    ) -> String {
        let names = aliases.map { #""\#($0)":"\#($0)-a","# }.joined()
        let time = observedAt.map { #""observedAt":"\#($0)","# } ?? ""
        return #"{"version":1,\#(names)\#(time)"windows":\#(windows ?? "[\(window)]")\#(extra),"provider":"codex"}"#
    }

    private func transport(_ input: String) throws -> String {
        try run(["manual", "--input", "in", "--format", "transport"], files: ["in": input])
    }

    private func refusal(_ input: String) -> String? {
        let error = #expect(throws: UsageError.self) { try transport(input) }
        guard case .notTransportable(1, let reason) = error else { return nil }
        return reason
    }

    @Test func completeRecordIsNormalized() throws {
        let output = try transport(record(#"""
        ,"resets":[{"scope":"full","count":1000,"expiresAt":"2030-01-03T00:00:00Z"},
        {"scope":"full","count":1,"expiresAt":"2030-01-04T00:00:00Z"}],
        "balances":[{"kind":"usage","amount":-1000000000,"unit":"USD"},{"kind":"promo","amount":0,"unit":"ACU"},
        {"kind":"ondemand","amount":1.5,"unit":"Credits"}]
        """#))
        #expect(output == """
        {"account":"account-a","balances":[{"amount":-1000000000,"kind":"usage","unit":"usd"},\
        {"amount":0,"kind":"promo","unit":"acu"},{"amount":1.5,"kind":"ondemand","unit":"credits"}],\
        "confidence":"unverified","machine":"machine-a","observedAt":"2030-01-01T11:58:00Z","provider":"codex",\
        "resets":[{"count":1000,"expiresAt":"2030-01-03T00:00:00Z","scope":"full"},\
        {"count":1,"expiresAt":"2030-01-04T00:00:00Z","scope":"full"}],"source":"manual","version":1,\
        "windows":[{"resetsAt":"2030-01-03T00:00:00Z","scope":"weekly","usedPercent":40}],"workspace":"workspace-a"}
        """)
    }

    @Test func missingRequiredFieldsAreRefused() {
        for field in ["account", "workspace", "machine"] {
            let others = ["account", "workspace", "machine"].filter { $0 != field }
            #expect(refusal(record(aliases: others)) == "\(field) is unknown")
        }
        #expect(refusal(record(observedAt: nil)) == "observedAt is unknown")
        #expect(refusal(record(windows: "null")) == "windows, resets, and balances are all unknown")
        #expect(refusal(record(windows: #"[{"scope":"weekly","usedPercent":4}]"#)) == "a window has no resetsAt")
    }

    @Test func missingAndEmptyWindowsDiffer() throws {
        let empty = record(windows: "[]"), missing = record(windows: "null")
        #expect(try transport(empty).contains(#""windows":[]"#))
        for known in [#","resets":[]"#, #","balances":[{"kind":"usage","amount":0,"unit":"usd"}]"#] {
            #expect(try !transport(record(windows: "null", known)).contains("windows"))
        }
        #expect(try observe("manual", empty)[0].windows == [])
        #expect(try observe("manual", missing)[0].windows == nil)
        func text(_ input: String) throws -> String {
            try run(["manual", "--input", "in", "--format", "text"], files: ["in": input])
        }
        #expect(try text(empty).contains("Limits: none"))
        #expect(try text(missing).contains("Limits: unknown"))
    }

    @Test func onlyKnownNoneBecomesAnEmptyResetList() throws {
        #expect(try transport(record(#","resets":[{"scope":"full","count":0}]"#)).contains(#""resets":[]"#))
        #expect(try transport(record(#","resets":[]"#)).contains(#""resets":[]"#))
        #expect(try !transport(record()).contains("resets\":"))
        #expect(refusal(record(#","resets":[{"scope":"full","count":1}]"#)) == "a reset has no expiresAt")
    }

    @Test(arguments: [
        (#""resets":[{"scope":"full","count":1001,"expiresAt":"2030-01-03T00:00:00Z"}]"#,
         "a reset count is outside 0 to 1000"),
        (#""resets":[{"scope":"full","count":1,"expiresAt":"2030-01-03T00:00:00.1Z"},{"scope":"full","count":2,"expiresAt":"2030-01-03T00:00:00Z"}]"#,
         "a reset grant is repeated"),
        (#""balances":[{"kind":"usage","amount":1,"unit":"EUR"}]"#, "a balance unit is not credits, acu, or usd"),
        (#""balances":[{"kind":"usage","amount":1000000000.5,"unit":"usd"}]"#, "a balance amount is beyond 1000000000"),
        (#""balances":[{"kind":"usage","amount":-1000000001,"unit":"usd"}]"#, "a balance amount is beyond 1000000000"),
        (#""balances":[{"kind":"usage","amount":1,"unit":"usd"},{"kind":"usage","amount":1,"unit":"USD"}]"#,
         "a balance is repeated")
    ])
    func unrepresentableValuesAreRefusedButStayInGeneralJSON(field: String, reason: String) throws {
        #expect(refusal(record("," + field)) == reason)
        #expect(try observe("manual", record("," + field)).count == 1)
    }

    @Test func overageIsRefusedButStaysInGeneralJSON() throws {
        func windows(_ used: String) -> String {
            record(windows: #"[{"scope":"weekly","usedPercent":\#(used),"resetsAt":"2030-01-03T00:00:00Z"}]"#)
        }
        #expect(try transport(windows("100")).contains(#""usedPercent":100}"#))
        for used in ["100.01", "111"] {
            #expect(refusal(windows(used)) == "a usedPercent is outside 0 to 100")
        }
        #expect(try observe("manual", windows("111"))[0].windows?.map(\.usedPercent) == [111])
    }

    @Test func atMost32GrantsAreExported() throws {
        func grants(_ count: Int) -> String {
            let list = (0..<count).map {
                #"{"scope":"full","count":1,"expiresAt":"2030-01-03T00:00:\#($0 + 10)Z"}"#
            }
            return record(#","resets":[\#(list.joined(separator: ","))]"#)
        }
        #expect(try transport(grants(32)).components(separatedBy: "expiresAt").count == 33)
        #expect(refusal(grants(33)) == "there are more than 32 reset grants")
        #expect(try observe("manual", grants(33))[0].resets?.count == 33)
    }

    @Test(arguments: ["sk-synthetic", "pk-synthetic", "xoxb-synthetic", "akiasynthetic", "abcdef0123456789"])
    func credentialLikeAliasesAreRejectedEverywhere(alias: String) {
        for field in ["account", "workspace", "machine"] {
            #expect(throws: UsageError.invalidAlias(field: field)) {
                try observe("manual", #"{"version":1,"provider":"codex","\#(field)":"\#(alias)"}"#)
            }
            #expect(throws: UsageError.invalidAlias(field: field)) {
                try observe("codex-rollout", "", ["--\(field)", alias])
            }
        }
        #expect(throws: UsageError.invalidAlias(field: "account")) {
            try UsageProfiles.load(Data("""
            {"version":1,"profiles":[{"provider":"claude","account":"\(alias)","match":{"accountID":"synthetic"}}]}
            """.utf8))
        }
    }

    @Test(arguments: ["sketch", "desk-1", "workspace-personal", "machine-a", "engineeringworkspace"])
    func ordinaryAliasesAreAccepted(alias: String) throws {
        try Alias.validate(alias, field: "account")
    }

    @Test func repeatedWindowScopesAreRefused() {
        let window = UsageWindow(scope: .weekly, usedPercent: 1, resetsAt: now)
        let observation = UsageObservation(
            provider: .codex, account: "a", workspace: "w", machine: "m", source: .manual,
            confidence: .unverified, observedAt: now, windows: [window, window]
        )
        #expect(throws: UsageError.notTransportable(record: 1, reason: "a window scope is repeated")) {
            try UsageTransport.records(from: [observation])
        }
    }

    @Test func oneBadRecordRefusesTheWholeExport() {
        let input = "[\(codexBar()),\(codexBar(organization: "Another Team"))]"
        #expect(throws: UsageError.notTransportable(record: 2, reason: "account is unknown")) {
            try run(
                ["codexbar", "--input", "in", "--profiles", "p", "--machine", "machine-a", "--format", "transport"],
                files: ["in": input, "p": profiles]
            )
        }
    }
}
