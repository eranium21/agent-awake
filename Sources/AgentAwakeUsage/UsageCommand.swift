import Foundation

public enum UsageCommand {
    public static let help = """
    Usage: agent-awake-usage <source> --input <file|-> [options]

    Reads one saved usage file and prints observations. It never contacts a provider,
    searches for files, or writes anything.

    Sources:
      codexbar            Saved output of `codexbar usage --format json`
      claude-statusline   JSON that Claude Code passes to a status line command
      codex-rollout       One Codex session .jsonl file
      manual              A hand-written observation

    Options:
      --input <file|->      Input file, or - for standard input (required)
      --format <json|text|transport>
                            json prints one version 1 object per line (default)
                            transport is a strict subset of json that refuses incomplete records
      --max-age <minutes>   Age after which a reading is stale (default: 15)
      --profiles <file>     codexbar only: private file that maps identities to aliases
      --machine <alias>     Opaque machine alias (not for manual)
      --account <alias>     Native sources only: account alias, exported as unverified
      --workspace <alias>   Native sources only: workspace alias, exported as unverified
    """

    private enum Source: String {
        case codexbar, manual
        case claudeStatusline = "claude-statusline"
        case codexRollout = "codex-rollout"

        var options: Set<String> {
            let common: Set = ["--input", "--format", "--max-age"]
            switch self {
            case .codexbar: return common.union(["--profiles", "--machine"])
            case .manual: return common
            case .claudeStatusline, .codexRollout: return common.union(["--account", "--workspace", "--machine"])
            }
        }
    }

    /// `read` receives a path, or `-` for standard input.
    public static func run(arguments: [String], now: Date, read: (String) throws -> Data) throws -> String {
        if arguments.isEmpty || arguments.contains("--help") || arguments.contains("-h") { return help }
        guard let source = Source(rawValue: arguments[0]) else {
            throw UsageError.arguments("Unknown source. Run with --help for usage.")
        }
        let options = try parse(arguments.dropFirst(), allowed: source.options)
        guard let input = options["--input"] else {
            throw UsageError.arguments("--input is required. Run with --help for usage.")
        }
        let format = options["--format"] ?? "json"
        guard ["json", "text", "transport"].contains(format) else {
            throw UsageError.arguments("--format must be json, text, or transport.")
        }
        guard let minutes = Double(options["--max-age"] ?? "15"), minutes.isFinite, minutes > 0 else {
            throw UsageError.arguments("--max-age must be a positive number of minutes.")
        }
        for field in ["account", "workspace", "machine"] {
            try Alias.validate(options["--\(field)"], field: field)
        }

        let policy = FreshnessPolicy(now: now, maxAge: minutes * 60)
        let aliases = AssertedAliases(
            account: options["--account"], workspace: options["--workspace"], machine: options["--machine"]
        )
        let profiles = try options["--profiles"].map { try UsageProfiles.load(read($0)) }
        let data = try read(input)

        let observations: [UsageObservation]
        switch source {
        case .codexbar:
            observations = try CodexBarSource.observations(
                from: data, profiles: profiles, machine: aliases.machine, policy: policy
            )
        case .manual:
            observations = [try ManualSource.observation(from: data, policy: policy)]
        case .claudeStatusline:
            observations = [try ClaudeStatusLineSource.observation(from: data, aliases: aliases, policy: policy)]
        case .codexRollout:
            observations = [try CodexRolloutSource.observation(from: data, aliases: aliases, policy: policy)]
        }
        guard !observations.isEmpty else { throw UsageError.noObservation }

        switch format {
        case "text":
            return observations.map { UsageText.render($0, collectedAt: now) }.joined(separator: "\n\n")
        case "transport":
            return try UsageJSON.export(UsageTransport.records(from: observations))
        default:
            return try UsageJSON.export(observations)
        }
    }

    private static func parse(_ arguments: ArraySlice<String>, allowed: Set<String>) throws -> [String: String] {
        var options: [String: String] = [:]
        var rest = arguments
        while let name = rest.popFirst() {
            guard allowed.contains(name) else {
                throw UsageError.arguments("Unsupported option for this source. Run with --help for usage.")
            }
            guard let value = rest.popFirst(), options.updateValue(value, forKey: name) == nil else {
                throw UsageError.arguments("\(name) needs exactly one value.")
            }
        }
        return options
    }
}

enum UsageText {
    static func render(_ observation: UsageObservation, collectedAt: Date) -> String {
        var lines = [
            "Provider: \(observation.provider == .claude ? "Claude" : "Codex")",
            "Account: \(observation.account ?? "unknown")",
            "Workspace: \(observation.workspace ?? "unknown")",
            "Machine: \(observation.machine ?? "unknown")",
            "Source: \(observation.source.rawValue)",
            "Confidence: \(observation.confidence.rawValue)",
            "Observed: \(observation.observedAt.map(UsageJSON.string) ?? "unknown")",
            "Collected: \(UsageJSON.string(collectedAt))"
        ]
        /// An empty list is a fact. A missing one is not.
        func summarize(_ title: String, _ isEmpty: Bool?) {
            guard isEmpty != false else { return }
            lines.append("\(title): \(isEmpty == nil ? "unknown" : "none")")
        }
        summarize("Limits", observation.windows?.isEmpty)
        for window in observation.windows ?? [] {
            let reset = window.resetsAt.map(UsageJSON.string) ?? "unknown"
            lines.append(
                "\(window.scope.rawValue.capitalized): \(number(window.usedPercent))% used, "
                    + "\(number(max(0, 100 - window.usedPercent)))% left, resets \(reset)"
            )
        }
        for reset in observation.resets ?? [] {
            let expiry = reset.expiresAt.map(UsageJSON.string) ?? "unknown"
            lines.append("Resets available (\(reset.scope.rawValue)): \(reset.count), expires \(expiry)")
        }
        summarize("Resets available", observation.resets?.isEmpty)
        for balance in observation.balances ?? [] {
            lines.append("Balance (\(balance.kind.rawValue)): \(number(balance.amount)) \(balance.unit)")
        }
        summarize("Balance", observation.balances?.isEmpty)
        return lines.joined(separator: "\n")
    }

    private static func number(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...2)).grouping(.never).locale(Locale(identifier: "en_US_POSIX")))
    }
}
