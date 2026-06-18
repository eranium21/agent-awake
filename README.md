# Agent Awake

Agent Awake is a tiny macOS menu bar app for keeping local coding agents running.

It has three modes:

- **Agent Mode** uses an IOKit power assertion to prevent normal idle sleep.
- **Display Awake** uses an IOKit power assertion to keep the display awake, similar to Caffeine-style apps.
- **Closed-Lid Mode** additionally runs `pmset -a disablesleep 1` through a macOS administrator prompt, then restores it with `pmset -a disablesleep 0` when disabled or when the app quits. When closed-lid mode is enabled, the app also installs a privileged fallback restore timer.

Closed-lid mode is intentionally explicit because a closed MacBook has reduced cooling. Use it only for short periods, keep the Mac ventilated, and avoid carrying it in a confined bag while it is hot or doing heavy work.

The default auto-stop timer is 30 minutes. You can choose 1, 2, or 4 hours, or choose Never for normal Agent Mode and Display Awake. Closed-Lid Mode always uses a timer; if no timer is selected, it falls back to 30 minutes.

## Build

```bash
cd agent-awake
chmod +x scripts/build-app.sh
scripts/build-app.sh
```

The script writes:

```text
dist/Agent Awake.app
```

Open it with:

```bash
open "dist/Agent Awake.app"
```

## Icons

The menu bar icon is drawn in AppKit as a template image so macOS can tint it correctly. The bundle icon is generated from source:

```bash
python3 scripts/generate-icons.py
```

## Recovery

If the app, fallback timer, or machine exits while closed-lid mode is enabled, restore normal sleep manually:

```bash
sudo pmset -a disablesleep 0
```

You can inspect current power assertions with:

```bash
pmset -g assertions
```

## OSS Notes

This overlaps with existing projects like KeepingYouAwake and Caffeine for normal idle and display sleep. The differentiated piece is a small, agent-focused menu bar app that exposes closed-lid mode clearly, with warnings, an auto-stop menu, restore-on-quit behavior, and a privileged fallback restore timer.

Before releasing publicly:

- Add screenshots and a signed release build.
- Decide whether closed-lid mode should be enabled only when power is connected.
- Add a launch-at-login toggle.
- Add startup detection for `disablesleep`.
