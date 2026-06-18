# Agent Awake

Agent Awake is a small macOS menu bar app for keeping local coding agents, scripts, and long-running terminal jobs alive.

It is built for the practical problem of leaving agents to work while you step away from the keyboard. It can prevent normal idle sleep, keep the display awake, and, when explicitly enabled, keep a Mac running for a short timed session while the lid is closed.

## Features

- **Agent Mode** prevents idle system sleep using a macOS IOKit power assertion. Use this when terminal agents, local development servers, build jobs, imports, or sync scripts should keep running while you are away.
- **Display Awake** prevents display sleep using a separate IOKit assertion. It replaces the common Caffeine-style workflow when you simply want the screen to stay on.
- **Closed-Lid Mode** enables `pmset -a disablesleep 1` through a macOS administrator prompt. This is for short, explicit sessions where the Mac should continue running even when the lid is closed.
- **Auto Stop** defaults to 30 minutes. You can choose 1, 2, or 4 hours, or choose Never for normal Agent Mode and Display Awake.
- **Closed-lid safety timer** always uses a timer. If no timer is selected, it falls back to 30 minutes and also installs a privileged restore timer.
- **Restore on quit** releases app-held power assertions and attempts to restore normal sleep settings when the app exits.
- **Power status summary** shows whether Agent Awake is holding system or display sleep assertions, and warns if another app such as Caffeine is still active.
- **Custom menu bar icon** uses a macOS template image so it renders correctly in light and dark menu bars.
- **Native Swift app** with no runtime dependencies beyond macOS system tools.

## Modes

| Mode | What It Does | Requires Admin? | Timer Behavior |
| --- | --- | --- | --- |
| Agent Mode | Prevents normal idle system sleep | No | Uses selected Auto Stop, default 30m |
| Display Awake | Keeps the display awake | No | Uses selected Auto Stop, default 30m |
| Closed-Lid Mode | Disables sleep with `pmset -a disablesleep 1` | Yes | Always timed, default 30m |

## Safety

Closed-Lid Mode is intentionally explicit because a closed MacBook has reduced cooling. Use it only for short periods, keep the Mac ventilated, and avoid carrying it in a confined bag while it is hot or doing heavy work.

If anything goes wrong while Closed-Lid Mode is enabled, restore normal sleep manually:

```bash
sudo pmset -a disablesleep 0
```

Inspect current power assertions with:

```bash
pmset -g assertions
```

## Build

Requirements:

- macOS 13 or newer
- Xcode Command Line Tools
- Swift 6-compatible toolchain

Build the app bundle:

```bash
chmod +x scripts/build-app.sh
scripts/build-app.sh
```

The script writes:

```text
dist/Agent Awake.app
```

Run it:

```bash
open "dist/Agent Awake.app"
```

Agent Awake is a menu bar app. It does not open a normal window. Look for the bolt icon in the macOS menu bar.

## Icons

The menu bar icon is drawn in AppKit as a template image so macOS can tint it correctly.

The bundle icon is generated from source:

```bash
python3 scripts/generate-icons.py
```

The generated files live in:

```text
Resources/AppIcon.icns
Resources/AppIcon.iconset/
```

## Development

Useful local commands:

```bash
swift build -c release
scripts/build-app.sh
plutil -lint Info.plist
codesign --verify --deep --strict --verbose=2 "dist/Agent Awake.app"
```

Power assertion debugging:

```bash
pmset -g assertions
pgrep -fl AgentAwake
```

Stop a running development build:

```bash
pkill -x AgentAwake
```

## Comparison

Agent Awake overlaps with tools such as KeepingYouAwake and Caffeine for normal idle and display sleep.

The difference is the agent-focused workflow:

- system sleep prevention for background agents
- display-awake replacement for Caffeine-style use
- explicit closed-lid mode with warnings
- 30-minute default auto-stop
- privileged fallback restore for closed-lid mode
- one tiny menu bar app instead of multiple utilities

## Roadmap

- Make the repository public after final privacy and safety review
- Signed and notarized release builds
- Screenshots in the README
- Launch-at-login toggle
- Startup detection for a lingering `disablesleep` setting
- Optional AC-power-only requirement for Closed-Lid Mode
- Shorter preset timers such as 10 and 15 minutes

## License

MIT
