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

Use `--input -` for standard input. `--format transport` is described [below](#strict-transport-format). `--format text` also shows the collection time and spells out unknown values. `--max-age` sets the age in minutes after which a reading is stale (default 15).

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
| `windows` | Array of `scope`, `usedPercent`, optional `resetsAt`. Missing when unknown, empty when there are known to be none |
| `resets` | Optional array of `scope`, `count`, optional `expiresAt`. Lists every usable reset, so an empty array means none |
| `balances` | Optional array of `kind`, `amount`, `unit` |

`scope` is `session`, `weekly`, `opus`, `fable`, or `full`. `kind` is `usage`, `promo`, or `ondemand`. `usedPercent` can exceed 100. Remaining is `max(0, 100 - usedPercent)`.

```json
{"account":"account-a","balances":[{"amount":0,"kind":"usage","unit":"credits"}],"confidence":"verified","machine":"machine-a","observedAt":"2030-01-01T12:00:00Z","provider":"codex","source":"codexbar","version":1,"windows":[{"resetsAt":"2030-01-05T00:00:00Z","scope":"weekly","usedPercent":40}],"workspace":"workspace-a"}
```

### Strict transport format

`--format transport` prints the same version 1 JSON Lines, restricted for consumers that need complete records:

- `account`, `workspace`, `machine`, and `observedAt` are required, along with at least one of `windows`, `resets`, or `balances`. A field that is unknown stays missing. It never becomes an empty array.
- Every window has `resetsAt` and a `usedPercent` from 0 to 100, and each scope appears once. Overage above 100 is refused, not capped. Use `json` to keep it.
- Every reset has `expiresAt` and a `count` from 0 to 1000. Each pair of `scope` and `expiresAt` appears once, with at most 32 entries.
- A reset with count zero and no expiry is left out, so known "no resets" becomes `"resets":[]`. Unknown resets stay missing.
- Balance units are lowercase `credits`, `acu`, or `usd`. Amounts are signed, up to 1,000,000,000 either way. Each pair of `kind` and `unit` appears once.

If any record does not fit, the command prints nothing to standard output, exits with status 1, and names the record number and the reason. It never fills in a value. `confidence` is passed through, so consumers must still check it. Claude status line input has no observation time and is always refused.

### Confidence

- `verified`: CodexBar reported an identity that matches exactly one profile, the reading is recent, its limits do not contradict each other, and `dataConfidence` is `exact`, `percentOnly`, or absent. For Codex OAuth and PAT sources, absent does not count, because CodexBar omits it there when it could not read every limit.
- `stale`: the reading is older than `--max-age`, or one of its windows has already reset.
- `unverified`: anything else, including every fresh native or manual reading, a missing or future timestamp, and an identity that matches no profile or several.

`stale` takes priority. An unmatched CodexBar identity leaves `account` and `workspace` out.

### Mapping rules

- Session and weekly limits are recognized by duration, not position, so a lone weekly limit stays weekly.
- Model limits are exported only for Opus and Fable. Other limits have no version 1 scope and are omitted.
- If one source reports different values for the same scope, that scope is omitted and the record is not `verified`.
- CodexBar and native input never say that there are no limits, so `windows` is missing rather than empty. Only `manual` can state an empty list.
- Codex reset credits use the scope `full`, with one entry per expiry. They are omitted if the listed credits do not add up to the reported count. Claude resets are not read from CodexBar. Codex credits and Claude prepaid usage credits use the kind `usage`.
- CodexBar balances and resets are omitted when they are older than the reading they came with or dated in the future.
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

`match` compares these CodexBar fields, ignoring case: `email`, `accountID`, `organization`, `plan` (`loginMethod`), and `via` (`source`). Every field you list must be present, not blank, and equal. A profile needs an `email` or `accountID`. If it names a workspace, it also needs an `organization`, `plan`, or `accountID`, because one email can belong to both a Team and a personal workspace.

Within one provider, each pair of `account` and `workspace` aliases must be unique. Different accounts can share a workspace alias only if both profiles match the same `organization`.

Aliases are 1-24 lowercase letters, digits, or hyphens. This rejects emails and paths. Values that look like credentials are also rejected: known prefixes such as `sk-`, and unbroken runs of 16 or more characters that mix letters and digits. The tool cannot tell whether an alias is a real name, so choose neutral ones.

## Manual input

Manual input uses the export's field names without `source` and `confidence`. List every usable reset: an empty `windows`, `resets`, or `balances` array states that there are none, so leave the field out if you do not know. Each window takes either `usedPercent` or `remainingPercent`.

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
