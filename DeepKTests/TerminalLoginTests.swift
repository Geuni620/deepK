import Foundation

/// 터미널에서 실행할 로그인 스크립트를 실제 zsh로 돌려 본다. 터미널 앱·브라우저·실제 CLI는 열지 않는다.
@main
private struct TerminalLoginTests {
    static func main() throws {
        quotingSurvivesSingleQuotes()
        try scriptRunsTheCommandAndLeavesTheMarker()
        try scriptUnsetsMissingEnvironment()
        try interruptedLoginStillLeavesTheMarker()
        try preparedScriptIsPrivate()
        print("TerminalLoginTests passed")
    }

    private static func quotingSurvivesSingleQuotes() {
        check(TerminalLogin.shellQuoted("plain") == "'plain'", "plain values are single-quoted")
        check(TerminalLogin.shellQuoted("it's") == "'it'\\''s'", "a single quote is closed, escaped and reopened")
    }

    private static func scriptRunsTheCommandAndLeavesTheMarker() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = directory.appendingPathComponent("config dir's value")
        let marker = directory.appendingPathComponent("finished")
        let configDirectory = directory.appendingPathComponent("claude config's dir").path
        let text = TerminalLogin.script(
            arguments: ["/bin/sh", "-c", "printf %s \"$CLAUDE_CONFIG_DIR\" > \"$1\"; exit 3", "login", output.path],
            environment: ["CLAUDE_CONFIG_DIR": configDirectory],
            markerPath: marker.path,
            title: "title with 'quotes'",
            successMessage: "done",
            failureMessage: "failed"
        )
        let result = try run(text, in: directory)
        check(try String(contentsOf: output, encoding: .utf8) == configDirectory, "the login sees the app's config directory")
        check(try String(contentsOf: marker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) == "3",
              "the marker carries the login's exit status")
        check(result.output.contains("failed") && !result.output.contains("done"), "a failed login says so: \(result.output)")
        check(!FileManager.default.fileExists(atPath: result.script.path), "the script removes itself")
    }

    private static func scriptUnsetsMissingEnvironment() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = directory.appendingPathComponent("value")
        let marker = directory.appendingPathComponent("finished")
        let text = TerminalLogin.script(
            arguments: ["/bin/sh", "-c", "printf %s \"${CLAUDE_CONFIG_DIR-unset}\" > \"$1\"", "login", output.path],
            environment: ["CLAUDE_CONFIG_DIR": nil],
            markerPath: marker.path,
            title: "title",
            successMessage: "done",
            failureMessage: "failed"
        )
        let result = try run(text, in: directory, environment: ["CLAUDE_CONFIG_DIR": "/shell/profile/value"])
        check(try String(contentsOf: output, encoding: .utf8) == "unset", "a value the app does not have is removed")
        check(result.output.contains("done"), "a finished login says so: \(result.output)")
    }

    /// Ctrl-C나 창 닫기로 끊긴 로그인도 표시 파일을 남겨 deepK가 10분을 기다리지 않게 한다.
    private static func interruptedLoginStillLeavesTheMarker() throws {
        for signal in ["HUP", "INT", "TERM"] {
            let directory = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }
            let marker = directory.appendingPathComponent("finished")
            let text = TerminalLogin.script(
                arguments: ["/bin/sh", "-c", "kill -\(signal) $PPID; sleep 0.3"],
                markerPath: marker.path,
                title: "title",
                successMessage: "done",
                failureMessage: "failed"
            )
            let result = try run(text, in: directory)
            check(try String(contentsOf: marker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) == "130",
                  "a \(signal) still leaves a failed marker")
            check(!result.output.contains("done"), "an interrupted login is not reported as finished: \(result.output)")
            check(!FileManager.default.fileExists(atPath: result.script.path), "an interrupted script still removes itself")
        }
    }

    /// 스크립트 폴더와 파일은 사용자만 읽고 실행할 수 있어야 한다. 터미널은 열지 않는다.
    private static func preparedScriptIsPrivate() throws {
        let base = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        let prepared = try TerminalLogin.prepare(arguments: ["/usr/bin/true"], providerTitle: "Test", in: base)
        let directoryMode = try FileManager.default.attributesOfItem(atPath: prepared.launch.directoryURL.path)[.posixPermissions] as? Int
        let scriptMode = try FileManager.default.attributesOfItem(atPath: prepared.scriptURL.path)[.posixPermissions] as? Int
        check(directoryMode == 0o700, "the login folder is private: \(String(directoryMode ?? -1, radix: 8))")
        check(scriptMode == 0o700, "the login script is private: \(String(scriptMode ?? -1, radix: 8))")
        check(prepared.scriptURL.deletingLastPathComponent() == prepared.launch.directoryURL
              && prepared.launch.markerURL.deletingLastPathComponent() == prepared.launch.directoryURL,
              "the script and marker live in the private folder")
    }

    private static func run(
        _ text: String,
        in directory: URL,
        environment: [String: String] = [:]
    ) throws -> (output: String, script: URL) {
        let script = directory.appendingPathComponent("login.command")
        try Data(text.utf8).write(to: script)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-f", script.path]
        process.environment = ["PATH": "/usr/bin:/bin", "TERM": "dumb"].merging(environment) { _, new in new }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (String(decoding: data, as: UTF8.self), script)
    }

    private static func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("deepk-terminal-login-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func check(_ condition: @autoclosure () throws -> Bool, _ message: String) {
        guard (try? condition()) == true else {
            fatalError("TerminalLoginTests failed: \(message)")
        }
    }
}
