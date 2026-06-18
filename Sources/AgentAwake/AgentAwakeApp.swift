import AppKit
import Foundation
import IOKit.pwr_mgt

@main
@MainActor
final class AgentAwakeApp: NSObject, NSApplicationDelegate {
    private static var retainedDelegate: AgentAwakeApp?

    private let defaultAutoStopSeconds = 30 * 60
    private let powerController = PowerController()
    private var statusItem: NSStatusItem?
    private var autoStopTimer: Timer?
    private var activeUntil: Date?
    private var selectedAutoStopSeconds: Int?

    static func main() {
        let app = NSApplication.shared
        let delegate = AgentAwakeApp()
        delegate.selectedAutoStopSeconds = delegate.defaultAutoStopSeconds
        retainedDelegate = delegate

        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        rebuildMenu()
    }

    func applicationWillTerminate(_ notification: Notification) {
        autoStopTimer?.invalidate()
        powerController.disableAwakeMode()
        powerController.disableDisplayAwakeMode()
        try? powerController.disableClosedLidMode()
    }

    @objc private func toggleAwakeMode() {
        do {
            if powerController.isAwakeModeEnabled {
                if powerController.isClosedLidModeEnabled {
                    try powerController.disableClosedLidMode()
                }
                powerController.disableAwakeMode()
                stopAutoTimerIfIdle()
            } else {
                try powerController.enableAwakeMode()
                applySelectedAutoStop()
            }
            rebuildMenu()
        } catch {
            showError(error)
        }
    }

    @objc private func toggleDisplayAwakeMode() {
        do {
            if powerController.isDisplayAwakeModeEnabled {
                powerController.disableDisplayAwakeMode()
                stopAutoTimerIfIdle()
            } else {
                try powerController.enableDisplayAwakeMode()
                applySelectedAutoStop()
            }
            rebuildMenu()
        } catch {
            showError(error)
        }
    }

    @objc private func toggleClosedLidMode() {
        do {
            if powerController.isClosedLidModeEnabled {
                try powerController.disableClosedLidMode()
                stopAutoTimerIfIdle()
            } else {
                guard try powerController.isRunningOnACPower() else {
                    showAlert(
                        title: "Connect Power",
                        message: "Closed-Lid Mode requires AC power. This keeps the riskiest mode short, explicit, and less likely to drain the battery while the Mac is closed."
                    )
                    return
                }

                guard confirmClosedLidMode() else {
                    return
                }

                try powerController.enableAwakeMode()
                let fallbackSeconds = ensureClosedLidAutoStop()
                try powerController.enableClosedLidMode(fallbackSeconds: fallbackSeconds)
            }
            rebuildMenu()
        } catch {
            showError(error)
        }
    }

    @objc private func setAutoStop(_ sender: NSMenuItem) {
        guard !powerController.isClosedLidModeEnabled else {
            showAlert(
                title: "Closed-Lid Mode Is Active",
                message: "Turn closed-lid mode off before changing the auto-stop timer. The current timer also has a privileged fallback restore."
            )
            return
        }

        autoStopTimer?.invalidate()
        autoStopTimer = nil
        activeUntil = nil
        selectedAutoStopSeconds = sender.tag > 0 ? sender.tag : nil

        guard let selectedAutoStopSeconds, powerController.hasActiveMode else {
            rebuildMenu()
            return
        }

        startAutoStop(seconds: selectedAutoStopSeconds)
        rebuildMenu()
    }

    @objc private func autoStopFired() {
        autoStopTimer?.invalidate()
        autoStopTimer = nil
        activeUntil = nil
        powerController.disableDisplayAwakeMode()
        powerController.disableAwakeMode()
        powerController.markClosedLidModeDisabledByFallback()
        rebuildMenu()
    }

    @objc private func showPowerStatus() {
        do {
            let status = try powerController.powerStatusSummary(
                autoStopStatus: autoStopStatusText()
            )
            showAlert(title: "Power Status", message: status)
        } catch {
            showError(error)
        }
    }

    @objc private func showAbout() {
        showAlert(
            title: "About Agent Awake",
            message: """
            Agent Awake is a small macOS menu bar app for keeping local agents and long-running jobs alive.

            Agent Mode prevents idle system sleep so terminal agents, scripts, and background work can continue.

            Display Awake keeps the screen on, similar to Caffeine-style apps.

            Closed-Lid Mode is an explicit admin-gated mode for short AC-powered sessions where the Mac should keep running with the lid closed. It always uses an auto-stop timer and tries to restore normal sleep on quit.
            """
        )
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private func stopAllModes() {
        autoStopTimer?.invalidate()
        autoStopTimer = nil
        activeUntil = nil
        powerController.disableDisplayAwakeMode()
        powerController.disableAwakeMode()
        try? powerController.disableClosedLidMode()
    }

    private func stopAutoTimerIfIdle() {
        guard !powerController.hasActiveMode else {
            return
        }

        autoStopTimer?.invalidate()
        autoStopTimer = nil
        activeUntil = nil
    }

    private func rebuildMenu() {
        guard let statusItem else {
            return
        }

        let hasActiveMode = powerController.hasActiveMode
        if let button = statusItem.button {
            button.image = makeStatusIcon(active: hasActiveMode)
            button.imageScaling = .scaleProportionallyDown
            button.toolTip = hasActiveMode ? "Agent Awake is active" : "Agent Awake is inactive"
        }

        let menu = NSMenu()

        let awakeItem = NSMenuItem(
            title: powerController.isAwakeModeEnabled ? "Agent Mode: On" : "Agent Mode: Off",
            action: #selector(toggleAwakeMode),
            keyEquivalent: ""
        )
        awakeItem.target = self
        awakeItem.state = powerController.isAwakeModeEnabled ? .on : .off
        menu.addItem(awakeItem)

        let displayAwakeItem = NSMenuItem(
            title: powerController.isDisplayAwakeModeEnabled ? "Display Awake: On" : "Display Awake: Off",
            action: #selector(toggleDisplayAwakeMode),
            keyEquivalent: ""
        )
        displayAwakeItem.target = self
        displayAwakeItem.state = powerController.isDisplayAwakeModeEnabled ? .on : .off
        menu.addItem(displayAwakeItem)

        let closedLidItem = NSMenuItem(
            title: powerController.isClosedLidModeEnabled ? "Closed-Lid Mode: On" : "Closed-Lid Mode: Off",
            action: #selector(toggleClosedLidMode),
            keyEquivalent: ""
        )
        closedLidItem.target = self
        closedLidItem.state = powerController.isClosedLidModeEnabled ? .on : .off
        menu.addItem(closedLidItem)

        menu.addItem(.separator())

        let autoStopItem = NSMenuItem(title: autoStopTitle(), action: nil, keyEquivalent: "")
        let autoStopMenu = NSMenu()
        addAutoStopOption(title: "30 Minutes", seconds: 30 * 60, to: autoStopMenu)
        addAutoStopOption(title: "1 Hour", seconds: 60 * 60, to: autoStopMenu)
        addAutoStopOption(title: "2 Hours", seconds: 2 * 60 * 60, to: autoStopMenu)
        addAutoStopOption(title: "4 Hours", seconds: 4 * 60 * 60, to: autoStopMenu)
        addAutoStopOption(title: "Never", seconds: nil, to: autoStopMenu)
        autoStopItem.submenu = autoStopMenu
        menu.addItem(autoStopItem)

        let powerStatusItem = NSMenuItem(title: "Show Power Status", action: #selector(showPowerStatus), keyEquivalent: "")
        powerStatusItem.target = self
        menu.addItem(powerStatusItem)

        let aboutItem = NSMenuItem(title: "About Agent Awake", action: #selector(showAbout), keyEquivalent: "")
        aboutItem.target = self
        menu.addItem(aboutItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit and Restore Sleep", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        self.statusItem?.menu = menu
    }

    private func ensureClosedLidAutoStop() -> Int {
        if let activeUntil {
            return max(60, Int(activeUntil.timeIntervalSinceNow.rounded(.up)))
        }

        let seconds = selectedAutoStopSeconds ?? defaultAutoStopSeconds
        selectedAutoStopSeconds = seconds
        startAutoStop(seconds: seconds)
        return seconds
    }

    private func applySelectedAutoStop() {
        autoStopTimer?.invalidate()
        autoStopTimer = nil
        activeUntil = nil

        guard let selectedAutoStopSeconds else {
            return
        }

        startAutoStop(seconds: selectedAutoStopSeconds)
    }

    private func startAutoStop(seconds: Int) {
        autoStopTimer?.invalidate()
        let interval = TimeInterval(seconds)
        activeUntil = Date().addingTimeInterval(interval)
        autoStopTimer = Timer.scheduledTimer(
            timeInterval: interval,
            target: self,
            selector: #selector(autoStopFired),
            userInfo: nil,
            repeats: false
        )
    }

    private func addAutoStopOption(title: String, seconds: Int?, to menu: NSMenu) {
        let item = NSMenuItem(title: title, action: #selector(setAutoStop(_:)), keyEquivalent: "")
        item.target = self
        item.tag = seconds ?? -1

        if let seconds {
            if let activeUntil {
                let remaining = max(0, Int(activeUntil.timeIntervalSinceNow))
                item.state = abs(remaining - seconds) < 10 ? .on : .off
            } else {
                item.state = selectedAutoStopSeconds == seconds ? .on : .off
            }
        } else {
            item.state = selectedAutoStopSeconds == nil && activeUntil == nil ? .on : .off
        }

        menu.addItem(item)
    }

    private func autoStopTitle() -> String {
        if let activeUntil {
            let remaining = max(0, Int(activeUntil.timeIntervalSinceNow))
            return "Auto Stop: \(formatDuration(seconds: remaining))"
        }

        guard let selectedAutoStopSeconds else {
            return "Auto Stop: Never"
        }

        return "Auto Stop: \(formatDuration(seconds: selectedAutoStopSeconds))"
    }

    private func autoStopStatusText() -> String {
        if let activeUntil {
            let remaining = max(0, Int(activeUntil.timeIntervalSinceNow))
            return "Active, stops in \(formatDuration(seconds: remaining))"
        }

        guard let selectedAutoStopSeconds else {
            return "Never"
        }

        return "Selected: \(formatDuration(seconds: selectedAutoStopSeconds))"
    }

    private func formatDuration(seconds: Int) -> String {
        let minutes = max(1, Int(ceil(Double(seconds) / 60.0)))
        if minutes < 60 {
            return "\(minutes)m"
        }

        let hours = minutes / 60
        let extraMinutes = minutes % 60
        return extraMinutes == 0 ? "\(hours)h" : "\(hours)h \(extraMinutes)m"
    }

    private func makeStatusIcon(active: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18))
        image.lockFocus()

        let circleRect = NSRect(x: 2.0, y: 2.0, width: 14.0, height: 14.0)
        let circlePath = NSBezierPath(ovalIn: circleRect)
        let boltPath = NSBezierPath()
        boltPath.move(to: NSPoint(x: 9.5, y: 13.3))
        boltPath.line(to: NSPoint(x: 6.4, y: 9.1))
        boltPath.line(to: NSPoint(x: 8.4, y: 9.1))
        boltPath.line(to: NSPoint(x: 7.7, y: 4.8))
        boltPath.line(to: NSPoint(x: 12.0, y: 10.0))
        boltPath.line(to: NSPoint(x: 9.8, y: 10.0))
        boltPath.close()

        NSColor.black.set()

        if active {
            circlePath.fill()
            if let context = NSGraphicsContext.current?.cgContext {
                context.saveGState()
                context.setBlendMode(.clear)
                boltPath.fill()
                context.restoreGState()
            }
        } else {
            circlePath.lineWidth = 1.7
            circlePath.stroke()
            boltPath.fill()
        }

        image.unlockFocus()
        image.isTemplate = true
        image.accessibilityDescription = active ? "Agent Awake active" : "Agent Awake inactive"
        return image
    }

    private func confirmClosedLidMode() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Enable closed-lid mode?"
        alert.informativeText = """
        This uses an administrator command to disable Mac sleep, including sleep caused by closing the lid. Use it only for short periods, keep the Mac ventilated, and avoid storing it in a confined bag while it is hot or doing heavy work.
        """
        alert.addButton(withTitle: "Enable")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func showError(_ error: Error) {
        showAlert(title: "Agent Awake Error", message: String(describing: error))
    }

    private func showAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}

final class PowerController {
    private(set) var isAwakeModeEnabled = false
    private(set) var isDisplayAwakeModeEnabled = false
    private(set) var isClosedLidModeEnabled = false

    private var awakeAssertionID = IOPMAssertionID(0)
    private var displayAssertionID = IOPMAssertionID(0)

    var hasActiveMode: Bool {
        isAwakeModeEnabled || isDisplayAwakeModeEnabled || isClosedLidModeEnabled
    }

    func enableAwakeMode() throws {
        guard !isAwakeModeEnabled else {
            return
        }

        awakeAssertionID = try createAssertion(
            type: kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            reason: "AgentAwake is keeping local agents running"
        )
        isAwakeModeEnabled = true
    }

    func disableAwakeMode() {
        guard isAwakeModeEnabled else {
            return
        }

        IOPMAssertionRelease(awakeAssertionID)
        awakeAssertionID = IOPMAssertionID(0)
        isAwakeModeEnabled = false
    }

    func enableDisplayAwakeMode() throws {
        guard !isDisplayAwakeModeEnabled else {
            return
        }

        displayAssertionID = try createAssertion(
            type: kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            reason: "AgentAwake is keeping the display awake"
        )
        isDisplayAwakeModeEnabled = true
    }

    func disableDisplayAwakeMode() {
        guard isDisplayAwakeModeEnabled else {
            return
        }

        IOPMAssertionRelease(displayAssertionID)
        displayAssertionID = IOPMAssertionID(0)
        isDisplayAwakeModeEnabled = false
    }

    func enableClosedLidMode(fallbackSeconds: Int) throws {
        guard !isClosedLidModeEnabled else {
            return
        }

        try setDisableSleep(true, fallbackSeconds: fallbackSeconds)
        isClosedLidModeEnabled = true
    }

    func disableClosedLidMode() throws {
        guard isClosedLidModeEnabled else {
            return
        }

        try setDisableSleep(false)
        isClosedLidModeEnabled = false
    }

    func markClosedLidModeDisabledByFallback() {
        isClosedLidModeEnabled = false
    }

    func powerStatus() throws -> String {
        try run(command: "/usr/bin/pmset", arguments: ["-g", "assertions"])
    }

    func isRunningOnACPower() throws -> Bool {
        let batteryStatus = try run(command: "/usr/bin/pmset", arguments: ["-g", "batt"])
        return batteryStatus.contains("AC Power")
    }

    func powerStatusSummary(autoStopStatus: String) throws -> String {
        let status = try powerStatus()
        let agentSystemAssertion = status.contains("AgentAwake is keeping local agents running")
        let agentDisplayAssertion = status.contains("AgentAwake is keeping the display awake")
        let caffeineAssertion = status.contains("(Caffeine)") || status.contains("Caffeine prevents sleep")

        var lines: [String] = [
            "Agent Mode: \(isAwakeModeEnabled ? "On" : "Off")",
            "Display Awake: \(isDisplayAwakeModeEnabled ? "On" : "Off")",
            "Closed-Lid Mode: \(isClosedLidModeEnabled ? "On" : "Off")",
            "Auto Stop: \(autoStopStatus)",
            "",
            "macOS Assertions:",
            "System idle sleep: \(agentSystemAssertion ? "Held by Agent Awake" : "Not held by Agent Awake")",
            "Display sleep: \(agentDisplayAssertion ? "Held by Agent Awake" : "Not held by Agent Awake")"
        ]

        if caffeineAssertion {
            lines.append("")
            lines.append("Caffeine is still keeping the display awake. Turn on Display Awake in Agent Awake, then quit Caffeine if you want one app.")
        }

        return lines.joined(separator: "\n")
    }

    private func createAssertion(type: CFString, reason: String) throws -> IOPMAssertionID {
        var assertionID = IOPMAssertionID(0)
        let result = IOPMAssertionCreateWithName(
            type,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason as CFString,
            &assertionID
        )

        guard result == kIOReturnSuccess else {
            throw PowerControllerError.assertionFailed(result)
        }

        return assertionID
    }

    private func setDisableSleep(_ disabled: Bool, fallbackSeconds: Int? = nil) throws {
        let command: String
        let pidFile = "/tmp/io.github.eranium21.agent-awake.restore.pid"

        if disabled {
            let seconds = max(60, fallbackSeconds ?? 2 * 60 * 60)
            command = [
                "pidfile=\(pidFile)",
                "if [ -f \"$pidfile\" ]; then kill \"$(cat \"$pidfile\")\" 2>/dev/null || true; rm -f \"$pidfile\"; fi",
                "/usr/bin/pmset -a disablesleep 1",
                "(/bin/sleep \(seconds); /usr/bin/pmset -a disablesleep 0; rm -f \(pidFile)) >/dev/null 2>&1 & echo $! > \"$pidfile\"",
            ].joined(separator: "; ")
        } else {
            command = [
                "pidfile=\(pidFile)",
                "if [ -f \"$pidfile\" ]; then kill \"$(cat \"$pidfile\")\" 2>/dev/null || true; rm -f \"$pidfile\"; fi",
                "/usr/bin/pmset -a disablesleep 0"
            ].joined(separator: "; ")
        }

        let script = "do shell script \(appleScriptQuoted(command)) with administrator privileges"
        _ = try run(command: "/usr/bin/osascript", arguments: ["-e", script])
    }

    private func appleScriptQuoted(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    private func run(command: String, arguments: [String]) throws -> String {
        let process = Process()
        let output = Pipe()
        let error = Pipe()

        process.executableURL = URL(fileURLWithPath: command)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = error

        do {
            try process.run()
        } catch {
            throw PowerControllerError.commandLaunchFailed(command, error.localizedDescription)
        }

        process.waitUntilExit()

        let outputData = output.fileHandleForReading.readDataToEndOfFile()
        let errorData = error.fileHandleForReading.readDataToEndOfFile()
        let outputText = String(data: outputData, encoding: .utf8) ?? ""
        let errorText = String(data: errorData, encoding: .utf8) ?? ""

        guard process.terminationStatus == 0 else {
            let message = errorText.isEmpty ? outputText : errorText
            throw PowerControllerError.commandFailed(command, message.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        return outputText.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum PowerControllerError: Error, CustomStringConvertible {
    case assertionFailed(IOReturn)
    case commandLaunchFailed(String, String)
    case commandFailed(String, String)

    var description: String {
        switch self {
        case .assertionFailed(let code):
            return "Could not create a macOS sleep-prevention assertion. IOKit returned \(code)."
        case .commandLaunchFailed(let command, let message):
            return "Could not launch \(command): \(message)"
        case .commandFailed(let command, let message):
            return "\(command) failed: \(message)"
        }
    }
}
