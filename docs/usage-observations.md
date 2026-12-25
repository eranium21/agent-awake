# Usage observations

`agent-awake-usage` converts one saved usage file into version 1 JSON records that another local tool can read. It is opt-in and read-only: it opens only the files you name, makes no network requests, starts no other program, and writes only to standard output.

## Sources

| Command | Input | Identity | Observation time |
| --- | --- | --- | --- |
| `codexbar` | Saved output of `codexbar usage --format json` | Matched against your profiles file | `usage.updatedAt`, or older if `ageSeconds` says so |
| `claude-statusline` | JSON that Claude Code passes to a status line command | Not in the input | Not in the input, so omitted |
| `codex-rollout` | One Codex session `.jsonl` file | Not in the input | Timestamp of the newest plan limit event |
| `manual` | JSON you write | Your own claim | Your own claim |

Running CodexBar itself can contact providers. This tool never does that for you.

```bash
swift run agent-awake-usage codexbar --input saved-usage.json --profiles profiles.json --machine machine-a
swift run agent-awake-usage claude-statusline --input statusline.json --account account-a --machine machine-a
swift run agent-awake-usage codex-rollout --input session.jsonl --account account-b
swift run agent-awake-usage manual --input manual.json --format text
```

Use `--input -` for standard input. `--format text` also shows the collection time and spells out unknown values. `--max-age` sets the age in minutes after which a reading is stale (default 15).

## JSON format, version 1

The output is JSON Lines: one object per observation. A single observation is therefore also a normal JSON document. **A missing field means unknown.** It never means zero.

| Field | Value |
| --- | --- |
| `version` | `1` |
| `provider` | `claude` or `codex` |
| `account`, `workspace`, `machine` | Opaque aliases, optional |
| `source` | `native`, `codexbar`, or `manual` |
| `confidence` | `verified`, `unverified`, or `stale` |
| `observedAt` | When the source measured the values, UTC ISO 8601, optional. It is never replaced by the collection time |
| `windows` | Array of `scope`, `usedPercent`, optional `resetsAt`. Empty when no limit is known |
| `resets` | Optional array of `scope`, `count`, optional `expiresAt` (the next expiry) |
| `balances` | Optional array of `kind`, `amount`, `unit` |

`scope` is `session`, `weekly`, `opus`, `fable`, or `full`. `kind` is `usage`, `promo`, or `ondemand`. `usedPercent` can exceed 100. Remaining is `max(0, 100 - usedPercent)`.

```json
{"account":"account-a","balances":[{"amount":0,"kind":"usage","unit":"credits"}],"confidence":"verified","machine":"machine-a","observedAt":"2030-01-01T12:00:00Z","provider":"codex","source":"codexbar","version":1,"windows":[{"resetsAt":"2030-01-05T00:00:00Z","scope":"weekly","usedPercent":40}],"workspace":"workspace-a"}
```

### Confidence

- `verified`: CodexBar reported an identity that matches exactly one profile, and the reading is recent.
- `stale`: the reading is older than `--max-age`, or one of its windows has already reset.
- `unverified`: anything else, including every fresh native or manual reading, a missing or future timestamp, and an identity that matches no profile or several.

`stale` takes priority. An unmatched CodexBar identity leaves `account` and `workspace` out.

### Mapping rules

- Session and weekly limits are recognized by duration, not position, so a lone weekly limit stays weekly.
- Model limits are exported only for Opus and Fable. Other limits have no version 1 scope and are omitted.
- If one source reports different values for the same scope, that scope is omitted.
- Codex reset credits use the scope `full`. Codex credits and Claude prepaid usage credits use the kind `usage`.
- CodexBar balances and resets are omitted when they are older than the reading they came with.
- Promotional and on-demand balances are available only through `manual`.

## Profiles

CodexBar output contains real identities. A profiles file maps them to aliases, so only the aliases are exported. The file is private: keep it outside any repository.

```json
{
  "version": 1,
  "profiles": [
    {
      "provider": "claude",
      "account": "account-a",
      "workspace": "workspace-team",
      "match": { "email": "person@example.com", "organization": "Example Team", "via": "web" }
    },
    {
      "provider": "claude",
      "account": "account-a",
      "workspace": "workspace-personal",
      "match": { "email": "person@example.com", "plan": "Example Personal", "via": "oauth" }
    }
  ]
}
```

`match` compares these CodexBar fields, ignoring case: `email`, `accountID`, `organization`, `plan` (`loginMethod`), and `via` (`source`). Every field you list must be present and equal. A profile needs an `email` or `accountID`. If it names a workspace, it also needs an `organization`, `plan`, or `accountID`, because one email can belong to both a Team and a personal workspace.

Aliases are 1-24 lowercase letters, digits, or hyphens. This rejects emails and paths, but the tool cannot tell whether an alias is a real name, so choose neutral ones.

## Manual input

Manual input uses the export's field names without `source` and `confidence`. Each window takes either `usedPercent` or `remainingPercent`.

```json
{
  "version": 1,
  "provider": "claude",
  "account": "account-b",
  "observedAt": "2030-01-01T12:00:00Z",
  "windows": [{ "scope": "fable", "remainingPercent": 75 }],
  "balances": [{ "kind": "promo", "amount": 5, "unit": "USD" }]
}
```

## Tests

`swift test` runs offline and uses synthetic fixtures only.
