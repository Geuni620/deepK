import Foundation

/// 터미널에서 실행할 로그인 스크립트를 실제 zsh로 돌려 본다. 터미널 앱·브라우저·실제 CLI는 열지 않는다.
@main
private struct TerminalLoginTests {
    static func main() async throws {
        quotingSurvivesSingleQuotes()
        try scriptRunsTheCommandAndLeavesTheMarker()
        try scriptUnsetsMissingEnvironment()
        try scriptIgnoresHostileZshenvOptionsAndAliases()
        try interruptedLoginStillLeavesTheMarker()
        try invalidEnvironmentKeyIsRejected()
        try preparedScriptIsPrivate()
        try await waitForCompletionHandlesMarkerTimeoutAndCancellation()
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
        let text = try TerminalLogin.script(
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
        let text = try TerminalLogin.script(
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

    /// 사용자의 `~/.zshenv`에 `ERR_EXIT`·`NO_CLOBBER`·`rm` 별칭이 있어도 표시 파일 생성과 자체 삭제가 깨지지 않아야 한다.
    private static func scriptIgnoresHostileZshenvOptionsAndAliases() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let zdotdir = directory.appendingPathComponent("zdotdir", isDirectory: true)
        try FileManager.default.createDirectory(at: zdotdir, withIntermediateDirectories: true)
        try Data("setopt ERR_EXIT\nsetopt NO_CLOBBER\nalias rm='exit 99'\n".utf8)
            .write(to: zdotdir.appendingPathComponent(".zshenv"))
        let marker = directory.appendingPathComponent("finished")
        let text = try TerminalLogin.script(
            arguments: ["/usr/bin/false"],
            markerPath: marker.path,
            title: "title",
            successMessage: "done",
            failureMessage: "failed"
        )
        let result = try run(text, in: directory, environment: ["ZDOTDIR": zdotdir.path])
        check(try String(contentsOf: marker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) == "1",
              "hostile .zshenv must not block marker creation on non-zero exit")
        check(!FileManager.default.fileExists(atPath: result.script.path),
              "hostile .zshenv must not block script self-deletion")
    }

    /// Ctrl-C나 창 닫기로 끊긴 로그인도 표시 파일을 남겨 deepK가 10분을 기다리지 않게 한다.
    private static func interruptedLoginStillLeavesTheMarker() throws {
        for signal in ["HUP", "INT", "TERM"] {
            let directory = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }
            let marker = directory.appendingPathComponent("finished")
            let text = try TerminalLogin.script(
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

    /// 잘못된 환경 변수 이름은 셸 스크립트에 보간되지 않고 거부되어야 한다.
    private static func invalidEnvironmentKeyIsRejected() throws {
        let base = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: base) }
        for badKey in ["", "1BAD", "FOO;echo pwned", "FOO=BAR", "FOO BAR"] {
            do {
                _ = try TerminalLogin.prepare(
                    arguments: ["/usr/bin/true"],
                    environment: [badKey: "value"],
                    providerTitle: "Test",
                    in: base
                )
                check(false, "invalid env key must be rejected: \(badKey)")
            } catch TerminalLogin.LaunchError.writeFailed {
            }
        }
        let leftover = try FileManager.default.contentsOfDirectory(atPath: base.path)
        check(leftover.isEmpty, "rejected prepare calls must not leave temp folders behind: \(leftover)")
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

    /// `waitForCompletion`은 마커가 생기면 폴더를 지우고 true, 시간 초과나 취소 시 폴더를 남기고 false를 반환한다.
    private static func waitForCompletionHandlesMarkerTimeoutAndCancellation() async throws {
        let base = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: base) }

        let completedPrepared = try TerminalLogin.prepare(arguments: ["/usr/bin/true"], providerTitle: "Test", in: base)
        let writer = Task {
            try? await Task.sleep(for: .milliseconds(50))
            try? Data("0\n".utf8).write(to: completedPrepared.launch.markerURL)
        }
        let completed = await TerminalLogin.waitForCompletion(
            completedPrepared.launch, timeout: 2, pollInterval: .milliseconds(20)
        )
        await writer.value
        check(completed, "waitForCompletion must return true when the marker appears")
        check(!FileManager.default.fileExists(atPath: completedPrepared.launch.directoryURL.path),
              "waitForCompletion must remove the temporary folder after marker detection")

        let timedOutPrepared = try TerminalLogin.prepare(arguments: ["/usr/bin/true"], providerTitle: "Test", in: base)
        let timedOut = await TerminalLogin.waitForCompletion(
            timedOutPrepared.launch, timeout: 0.12, pollInterval: .milliseconds(20)
        )
        check(!timedOut, "waitForCompletion must return false on timeout")
        check(FileManager.default.fileExists(atPath: timedOutPrepared.launch.directoryURL.path),
              "waitForCompletion must keep the folder when timing out")

        let cancelledPrepared = try TerminalLogin.prepare(arguments: ["/usr/bin/true"], providerTitle: "Test", in: base)
        let started = Date()
        let waiter = Task {
            await TerminalLogin.waitForCompletion(
                cancelledPrepared.launch, timeout: 10, pollInterval: .milliseconds(50)
            )
        }
        try await Task.sleep(for: .milliseconds(40))
        waiter.cancel()
        let cancelled = await waiter.value
        check(!cancelled && Date().timeIntervalSince(started) < 2,
              "waitForCompletion must return false promptly when cancelled")
        check(FileManager.default.fileExists(atPath: cancelledPrepared.launch.directoryURL.path),
              "waitForCompletion must keep the folder when cancelled")
    }

    private static func run(
        _ text: String,
        in directory: URL,
        environment: [String: String] = [:]
    ) throws -> (output: String, script: URL) {
        let script = directory.appendingPathComponent("login.command")
        try Data(text.utf8).write(to: script)
        // 실제 Terminal.app처럼 스크립트의 셔뱅으로 직접 실행한다(`zsh -f`를 강제하지 않는다).
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let process = Process()
        process.executableURL = script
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
