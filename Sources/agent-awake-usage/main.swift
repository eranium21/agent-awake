import AgentAwakeUsage
import Foundation

do {
    let output = try UsageCommand.run(arguments: Array(CommandLine.arguments.dropFirst()), now: Date()) { path in
        do {
            return path == "-"
                ? try FileHandle.standardInput.readToEnd() ?? Data()
                : try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
        } catch {
            throw UsageError.unreadableInput
        }
    }
    print(output)
} catch {
    let message = (error as? UsageError)?.description ?? "Could not read usage."
    FileHandle.standardError.write(Data("agent-awake-usage: \(message)\n".utf8))
    exit(1)
}
