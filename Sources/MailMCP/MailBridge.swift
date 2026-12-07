import Foundation
import MCPCommon

/// Runs the JXA script in `MailScript.swift` through osascript, one call at a time.
actor MailBridge {
    /// Mail can sit behind a modal dialog; never let a tool call hang longer than this.
    static let timeout: TimeInterval = 60

    func run(_ op: String, _ params: [String: Any]) async throws -> Any {
        var p = params
        p["op"] = op
        let input = String(decoding: try JSONSerialization.data(withJSONObject: p), as: UTF8.self)
        let output = try await Task.detached { try Self.exec(input) }.value

        guard let obj = try? JSONSerialization.jsonObject(with: output) as? [String: Any] else {
            let text = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw ToolError.failed("unexpected answer from Mail: \(text.prefix(300))")
        }
        if let message = obj["error"] as? String {
            let number = obj["number"] as? Int
            if number == -1743 || message.contains("Not authorized") || message.contains("-1743") {
                throw Self.notAuthorized
            }
            if number == -600 || message.contains("-600") {
                throw ToolError.failed("Mail is not running and could not be started.")
            }
            switch obj["kind"] as? String {
            case "notFound": throw ToolError.notFound(message)
            case "invalid": throw ToolError.invalid(message)
            default: throw ToolError.failed(message)
            }
        }
        return obj["result"] ?? NSNull()
    }

    static let notAuthorized = ToolError.access(
        "this app may not control Mail. Allow it in System Settings › Privacy & Security › Automation "
            + "(entry of the app that runs the server, e.g. Claude or Terminal, switch 'Mail' on).")

    /// Blocking. Reads both pipes to EOF before waiting, so large output cannot deadlock.
    private static func exec(_ input: String) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-l", "JavaScript", "-e", mailScript, input]
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice

        try process.run()

        let timedOut = Flag()
        let watchdog = DispatchWorkItem {
            if process.isRunning {
                timedOut.set()
                process.terminate()
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)

        let errBox = DataBox()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            errBox.data = err.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        process.waitUntilExit()
        watchdog.cancel()

        if timedOut.isSet {
            throw ToolError.failed(
                "Mail did not answer within \(Int(timeout)) s. Is a dialog open in Mail (e.g. a password prompt)?")
        }
        if process.terminationStatus != 0 {
            let text = String(decoding: errBox.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if text.contains("-1743") || text.contains("Not authorized") { throw notAuthorized }
            throw ToolError.failed("osascript failed: \(text.prefix(300))")
        }
        return data
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
}

private final class DataBox: @unchecked Sendable {
    var data = Data()
}
