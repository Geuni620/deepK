import AppKit
import Foundation

/// Claude Code·Antigravity CLI의 구독 로그인은 브라우저와 터미널 입력이 필요한 공식 명령이다.
/// deepK는 토큰을 다루지 않고, 그 명령을 터미널 창에서 실행한 뒤 끝났다는 표시 파일만 기다린다.
enum TerminalLogin {
    struct Launch {
        /// 로그인 명령이 끝나면 종료 코드를 담아 생기는 파일이다.
        let markerURL: URL
        let directoryURL: URL
    }

    enum LaunchError: LocalizedError {
        case terminalUnavailable
        case writeFailed(String)

        var errorDescription: String? {
            switch self {
            case .terminalUnavailable: DKLocalized("터미널 앱을 열지 못했습니다")
            case let .writeFailed(details): DKFormat("로그인 스크립트를 만들지 못했습니다: %1$@", details)
            }
        }
    }

    /// 셸이 그대로 읽는 작은따옴표 문자열이다.
    static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// 터미널에서 실행할 zsh 스크립트다. `environment`의 nil 값은 그 변수를 지운다.
    static func script(
        arguments: [String],
        environment: [String: String?] = [:],
        markerPath: String,
        title: String,
        successMessage: String,
        failureMessage: String
    ) -> String {
        var lines = [
            "#!/bin/zsh",
            "clear",
            "print -r -- \(shellQuoted(title))",
            "print"
        ]
        for key in environment.keys.sorted() {
            if let value = environment[key] ?? nil {
                lines.append("export \(key)=\(shellQuoted(value))")
            } else {
                lines.append("unset \(key)")
            }
        }
        lines += [
            arguments.map(shellQuoted).joined(separator: " "),
            "deepk_status=$?",
            "print -r -- \"$deepk_status\" > \(shellQuoted(markerPath))",
            "print",
            "if [ $deepk_status -eq 0 ]; then print -r -- \(shellQuoted(successMessage)); "
                + "else print -r -- \(shellQuoted(failureMessage)); fi",
            "rm -f -- \"$0\""
        ]
        return lines.joined(separator: "\n") + "\n"
    }

    /// 스크립트를 사용자만 읽을 수 있는 임시 폴더에 쓰고 터미널로 연다.
    @MainActor
    static func open(arguments: [String], environment: [String: String?] = [:], providerTitle: String) throws -> Launch {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("deepK-login-\(UUID().uuidString)", isDirectory: true)
        let scriptURL = directory.appendingPathComponent("login.command")
        let markerURL = directory.appendingPathComponent("finished")
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
            let text = script(
                arguments: arguments,
                environment: environment,
                markerPath: markerURL.path,
                title: DKFormat("deepK: %1$@ 로그인을 시작합니다. 브라우저가 열리면 구독 계정으로 로그인해 주세요.", providerTitle),
                successMessage: DKLocalized("로그인을 마쳤습니다. 이 창을 닫고 deepK로 돌아가세요."),
                failureMessage: DKLocalized("로그인을 마치지 못했습니다. 위 메시지를 확인해 주세요.")
            )
            try Data(text.utf8).write(to: scriptURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw LaunchError.writeFailed(error.localizedDescription)
        }
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            try? FileManager.default.removeItem(at: directory)
            throw LaunchError.terminalUnavailable
        }
        NSWorkspace.shared.open([scriptURL], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
        return Launch(markerURL: markerURL, directoryURL: directory)
    }

    /// 표시 파일이 생기면 true, 시간이 다 되거나 취소되면 false다.
    static func waitForCompletion(_ launch: Launch, timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !Task.isCancelled {
            if FileManager.default.fileExists(atPath: launch.markerURL.path) {
                try? FileManager.default.removeItem(at: launch.directoryURL)
                return true
            }
            try? await Task.sleep(for: .seconds(1))
        }
        // 터미널의 로그인이 아직 진행 중일 수 있어 폴더는 남긴다. 임시 폴더라 시스템이 정리한다.
        return false
    }
}
