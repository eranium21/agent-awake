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
            #expect(try observe("codexbar", input)[0].windows.isEmpty)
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

    @Test func resetCreditsNeedACurrentInventory() throws {
        func resets(updatedAt: String, expires: String) throws -> [UsageReset]? {
            try observe("codexbar", codexBar(
                provider: "codex",
                usageExtra: #","codexResetCredits":{"credits":[],"availableCount":2,"updatedAt":"\#(updatedAt)"}"#,
                extra: #","resetCredits":{"available":2,"nextExpiresAt":"\#(expires)"}"#
            ))[0].resets
        }
        #expect(try resets(updatedAt: "2030-01-01T11:58:00Z", expires: future)
            == [UsageReset(scope: .full, count: 2, expiresAt: UsageJSON.parseDate(future))])
        #expect(try resets(updatedAt: "2030-01-01T10:00:00Z", expires: future) == nil)
        #expect(try resets(updatedAt: "2030-01-01T11:58:00Z", expires: "2030-01-01T11:59:00Z") == nil)
    }

    @Test func failedFetchIsExplicitlyUnknownAndOtherProvidersAreSkipped() throws {
        let failed = #"{"provider":"codex","source":"cli","usage":null,"error":{"code":1,"message":"synthetic"}}"#
        let result = try observe("codexbar", "[\(failed),\(codexBar(provider: "other"))]")
        #expect(result == [UsageObservation(
            provider: .codex, source: .codexbar, confidence: .unverified, windows: []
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
        #expect(try observe("claude-statusline", "{}")[0].windows.isEmpty)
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
        #expect(result.windows.map(\.usedPercent) == [20])
        #expect(result.windows.map(\.scope) == [.weekly])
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
        #expect(result.windows.map(\.usedPercent) == [25, 10])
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
