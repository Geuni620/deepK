import Foundation

private final class SynchronizedBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ value: T) {
        self.value = value
    }

    func update(_ body: (inout T) -> Void) {
        lock.lock()
        body(&value)
        lock.unlock()
    }

    func get() -> T {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

private func writeFakeACPServer(at directory: URL) throws -> URL {
    let scriptURL = directory.appendingPathComponent("fake_agy_acp.py")
    let source = #"""
#!/usr/bin/env python3
import json
import os
import select
import sys
import time

mode = os.environ.get("FAKE_AGY_MODE", "ok")
log_path = os.environ.get("FAKE_AGY_LOG")

def log(event):
    if not log_path:
        return
    with open(log_path, "a", encoding="utf-8") as handle:
        handle.write(json.dumps(event, ensure_ascii=False) + "\n")

def send(obj):
    sys.stdout.write(json.dumps(obj, ensure_ascii=False) + "\n")
    sys.stdout.flush()

log({
    "event": "startup",
    "argv": sys.argv[1:],
    "cwd": os.getcwd(),
    "env": {
        "NO_BROWSER": os.environ.get("NO_BROWSER"),
        "GEMINI_API_KEY": os.environ.get("GEMINI_API_KEY"),
        "GOOGLE_API_KEY": os.environ.get("GOOGLE_API_KEY"),
        "GOOGLE_GENAI_USE_VERTEXAI": os.environ.get("GOOGLE_GENAI_USE_VERTEXAI"),
        "GOOGLE_APPLICATION_CREDENTIALS": os.environ.get("GOOGLE_APPLICATION_CREDENTIALS"),
    },
})

if mode == "oauth_prompt":
    sys.stdout.write("Please visit the following URL to authorize the application:\n")
    sys.stdout.write("https://accounts.google.com/o/oauth2/v2/auth?fake=1\n")
    sys.stdout.flush()
    time.sleep(5)
    sys.exit(0)

session_counter = 0
active_models = {}

for raw_line in sys.stdin:
    line = raw_line.strip()
    if not line:
        continue
    msg = json.loads(line)
    log({"event": "rx", "msg": msg})
    method = msg.get("method")
    req_id = msg.get("id")
    params = msg.get("params") or {}

    if method == "initialize":
        send({
            "jsonrpc": "2.0",
            "id": req_id,
            "result": {
                "protocolVersion": 1,
                "agentInfo": {"name": "Antigravity ACP Server", "version": "1.5.29"},
                "authMethods": [{"id": "oauth-personal", "name": "Continue with Google"}],
                "agentCapabilities": {"loadSession": True, "sessionCapabilities": {"close": {}}},
            },
        })
    elif method == "session/new":
        if mode == "auth_error":
            send({
                "jsonrpc": "2.0",
                "id": req_id,
                "error": {"code": -32000, "message": "Authentication required"},
            })
            continue
        session_counter += 1
        sid = f"sess-{session_counter}"
        active_models[sid] = "gemini-4-neon-high"
        send({
            "jsonrpc": "2.0",
            "id": req_id,
            "result": {
                "sessionId": sid,
                "models": {
                    "currentModelId": "gemini-4-neon-high",
                    "availableModels": [
                        {"modelId": "auto", "name": "Auto"},
                        {"modelId": "gemini-4-neon-high", "name": "Gemini 4 Neon (High)"},
                        {"modelId": "gemini-4-carbon-low", "name": "Gemini 4 Carbon (Low)"},
                        {"modelId": "gemini-4-hydrogen-low", "name": "Gemini 4 Hydrogen (Low)"},
                        {"modelId": "gemini-pro-orchestrator-neon", "name": "Orchestrator (Neon)"},
                        {"modelId": "claude-sonnet-5-5-low", "name": "Claude Sonnet 5.5 (Low)"},
                    ],
                },
                "_meta": {
                    "antigravity": {
                        "tier": {"name": "Google AI Ultra", "id": "g1-ultra-lite-tier"}
                    }
                },
            },
        })
    elif method == "session/set_model":
        sid = params["sessionId"]
        active_models[sid] = params["modelId"]
        send({"jsonrpc": "2.0", "id": req_id, "result": {}})
    elif method == "session/close":
        send({"jsonrpc": "2.0", "id": req_id, "result": {}})
    elif method == "session/cancel":
        log({"event": "cancelled", "sessionId": params.get("sessionId")})
    elif method == "session/prompt":
        sid = params["sessionId"]
        prompt_text = params["prompt"][0]["text"]
        if mode == "retry_reset":
            send({
                "jsonrpc": "2.0",
                "method": "session/update",
                "params": {
                    "sessionId": sid,
                    "update": {
                        "sessionUpdate": "agent_message_chunk",
                        "content": {"type": "text", "text": "잘못된 앞부분"},
                    },
                },
            })
            send({
                "jsonrpc": "2.0",
                "method": "session/update",
                "params": {
                    "sessionId": sid,
                    "update": {
                        "sessionUpdate": "agent_message_chunk",
                        "content": {"type": "text", "text": "안녕하세요"},
                        "_meta": {"retry": True, "reset": True},
                    },
                },
            })
            send({
                "jsonrpc": "2.0",
                "method": "session/update",
                "params": {
                    "sessionId": sid,
                    "update": {
                        "sessionUpdate": "agent_message_chunk",
                        "content": {"type": "text", "text": " 세계"},
                    },
                },
            })
            send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "end_turn"}})
        elif mode == "permission_request":
            send({
                "jsonrpc": "2.0",
                "id": 999,
                "method": "session/request_permission",
                "params": {
                    "sessionId": sid,
                    "toolCall": {"title": "run_command"},
                },
            })
            perm_reply = json.loads(sys.stdin.readline())
            log({"event": "perm_reply", "msg": perm_reply})
            send({
                "jsonrpc": "2.0",
                "method": "session/update",
                "params": {
                    "sessionId": sid,
                    "update": {
                        "sessionUpdate": "agent_message_chunk",
                        "content": {"type": "text", "text": "차단되어야 함"},
                    },
                },
            })
            send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "end_turn"}})
        elif mode == "slow_cancel":
            deadline = time.monotonic() + 5.0
            while time.monotonic() < deadline:
                ready, _, _ = select.select([sys.stdin], [], [], 0.05)
                if ready:
                    next_line = sys.stdin.readline().strip()
                    if next_line:
                        next_msg = json.loads(next_line)
                        log({"event": "rx_during_prompt", "msg": next_msg})
                        if next_msg.get("method") == "session/cancel":
                            send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "cancelled"}})
                            break
        else:
            model = active_models.get(sid, "unknown")
            chunks = [f"[{model}] ", "번역 결과"]
            if "<r1>" in prompt_text:
                chunks = ["<r1>이미지 번역</r1>"]
            elif "<a1>" in prompt_text:
                chunks = ["<a1>링크</a1>와 `code`"]
            for chunk in chunks:
                send({
                    "jsonrpc": "2.0",
                    "method": "session/update",
                    "params": {
                        "sessionId": sid,
                        "update": {
                            "sessionUpdate": "agent_message_chunk",
                            "content": {"type": "text", "text": chunk},
                        },
                    },
                })
            send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "end_turn"}})
"""#
    try source.write(to: scriptURL, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
    return scriptURL
}

private func readLogEvents(at url: URL) throws -> [[String: Any]] {
    let text = try String(contentsOf: url, encoding: .utf8)
    return text.split(whereSeparator: \.isNewline).compactMap { line in
        try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
    }
}

@main
struct GeminiTransportTests {
    static func main() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("deepk-gemini-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let server = try writeFakeACPServer(at: tempDir)

        try await testIsolationModelsAndStreaming(server: server, tempDir: tempDir)
        try await testRetryReset(server: server, tempDir: tempDir)
        try await testPermissionDeniedAndToolsError(server: server, tempDir: tempDir)
        try await testOAuthPromptTriggersAuthenticationRequired(server: server, tempDir: tempDir)
        try await testSessionNewAuthErrorTriggersAuthenticationRequired(server: server, tempDir: tempDir)
        try await testCancellationSendsSessionCancel(server: server, tempDir: tempDir)
        try await testExecutableResolver()

        print("GeminiTransportTests passed")
    }

    private static func testIsolationModelsAndStreaming(server: URL, tempDir: URL) async throws {
        let logURL = tempDir.appendingPathComponent("ok.jsonl")
        let client = GeminiTranslationClient(configuration: .init(
            executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: [server.path],
            environment: [
                "FAKE_AGY_MODE": "ok",
                "FAKE_AGY_LOG": logURL.path,
                // 차단 대상 API/클라우드 인증 변수가 주입돼도 자식 프로세스에는 넘기지 않아야 한다.
                "GEMINI_API_KEY": "secret-should-be-stripped",
                "GOOGLE_API_KEY": "secret-should-be-stripped",
                "GOOGLE_GENAI_USE_VERTEXAI": "true",
                "GOOGLE_APPLICATION_CREDENTIALS": "/tmp/fake-creds.json"
            ],
            requestTimeout: 10,
            translationTimeout: 10,
            prewarmEnabled: true
        ))
        defer { Task { await client.disconnect() } }

        try await client.connect(forceRefresh: true)
        let tier = await client.currentAccount
        precondition(tier == "Google AI Ultra", "expected tier label from _meta, got \(String(describing: tier))")

        let models = try await client.listModels()
        precondition(
            models.map(\.model) == ["gemini-4-hydrogen-low", "gemini-4-neon-high", "gemini-4-carbon-low"],
            "non-Gemini, orchestrator, and auto models must be filtered and default placed first: \(models)"
        )
        let hasPrepared = await client.hasPreparedSession
        precondition(hasPrepared, "connect should retain the clean session for prewarm")

        // 없는 모델이나 제외된 모델은 거부한다.
        do {
            _ = try await client.translate(text: "Hello", source: "English", target: "Korean", model: "claude-sonnet-5-5-low")
            preconditionFailure("excluded model must throw")
        } catch let error as GeminiTranslationClient.ClientError {
            precondition(error == .modelUnavailable("claude-sonnet-5-5-low"))
        }

        let partials = SynchronizedBox<[String]>([])
        let result = try await client.translate(
            text: "Hello world",
            source: "English",
            target: "Korean",
            model: "gemini-4-carbon-low",
            onPartialText: { snapshot in
                partials.update { $0.append(snapshot) }
            }
        )
        precondition(result == "[gemini-4-carbon-low] 번역 결과", "unexpected result: \(result)")
        precondition(partials.get() == ["[gemini-4-carbon-low] ", "[gemini-4-carbon-low] 번역 결과"])
        let timing = await client.lastCompletedTiming
        precondition(timing?.usedPreparedSession == true)

        let imageResult = try await client.translate(
            text: "<r1>Hello</r1>",
            source: "English",
            target: "Korean",
            model: "gemini-4-hydrogen-low",
            imageRegionMarkup: true
        )
        precondition(imageResult == "<r1>이미지 번역</r1>")

        let inlineResult = try await client.translate(
            text: "<a1>Link</a1> and `code`",
            source: "English",
            target: "Korean",
            model: "gemini-4-hydrogen-low",
            inlineMarkup: true
        )
        precondition(inlineResult == "<a1>링크</a1>와 `code`")

        try await Task.sleep(for: .milliseconds(100))
        await client.disconnect()

        let events = try readLogEvents(at: logURL)
        guard let startup = events.first(where: { ($0["event"] as? String) == "startup" }) else {
            preconditionFailure("missing startup event")
        }
        let argv = startup["argv"] as? [String] ?? []
        precondition(argv.contains("acp"))
        precondition(argv.contains("--stdio"))
        precondition(argv.contains("--disable-telemetry"))
        precondition(argv.contains("--include-default-customizations=false"))
        precondition(argv.contains("--sandbox"))

        let env = startup["env"] as? [String: Any] ?? [:]
        precondition((env["NO_BROWSER"] as? String) == "true")
        precondition(env["GEMINI_API_KEY"] is NSNull || env["GEMINI_API_KEY"] == nil)
        precondition(env["GOOGLE_API_KEY"] is NSNull || env["GOOGLE_API_KEY"] == nil)
        precondition(env["GOOGLE_GENAI_USE_VERTEXAI"] is NSNull || env["GOOGLE_GENAI_USE_VERTEXAI"] == nil)
        precondition(env["GOOGLE_APPLICATION_CREDENTIALS"] is NSNull || env["GOOGLE_APPLICATION_CREDENTIALS"] == nil)

        let methods = events.compactMap { ($0["msg"] as? [String: Any])?["method"] as? String }
        precondition(methods.contains("session/set_model"))
        precondition(methods.contains("session/close"))
    }

    private static func testRetryReset(server: URL, tempDir: URL) async throws {
        let client = GeminiTranslationClient(configuration: .init(
            executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: [server.path],
            environment: ["FAKE_AGY_MODE": "retry_reset"],
            requestTimeout: 10,
            translationTimeout: 10,
            prewarmEnabled: false
        ))
        defer { Task { await client.disconnect() } }

        let result = try await client.translate(
            text: "Hello world",
            source: "English",
            target: "Korean",
            model: "gemini-4-hydrogen-low"
        )
        precondition(result == "안녕하세요 세계", "retry reset must discard pre-retry text, got: \(result)")
    }

    private static func testPermissionDeniedAndToolsError(server: URL, tempDir: URL) async throws {
        let logURL = tempDir.appendingPathComponent("perm.jsonl")
        let client = GeminiTranslationClient(configuration: .init(
            executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: [server.path],
            environment: [
                "FAKE_AGY_MODE": "permission_request",
                "FAKE_AGY_LOG": logURL.path
            ],
            requestTimeout: 10,
            translationTimeout: 10,
            prewarmEnabled: false
        ))
        defer { Task { await client.disconnect() } }

        do {
            _ = try await client.translate(
                text: "Run ls",
                source: "English",
                target: "Korean",
                model: "gemini-4-hydrogen-low"
            )
            preconditionFailure("permission request must fail with toolsEnabled")
        } catch let error as GeminiTranslationClient.ClientError {
            guard case let .toolsEnabled(tool) = error else {
                preconditionFailure("expected toolsEnabled, got \(error)")
            }
            precondition(tool == "run_command")
        }

        let events = try readLogEvents(at: logURL)
        let permReply = events.first(where: { ($0["event"] as? String) == "perm_reply" })?["msg"] as? [String: Any]
        let outcome = ((permReply?["result"] as? [String: Any])?["outcome"] as? [String: Any])?["outcome"] as? String
        precondition(outcome == "cancelled", "permission request must be cancelled immediately")
    }

    private static func testOAuthPromptTriggersAuthenticationRequired(server: URL, tempDir: URL) async throws {
        let client = GeminiTranslationClient(configuration: .init(
            executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: [server.path],
            environment: ["FAKE_AGY_MODE": "oauth_prompt"],
            requestTimeout: 5,
            translationTimeout: 5,
            prewarmEnabled: false
        ))
        defer { Task { await client.disconnect() } }

        do {
            try await client.connect(forceRefresh: true)
            preconditionFailure("oauth prompt must throw authenticationRequired")
        } catch let error as GeminiTranslationClient.ClientError {
            guard case .authenticationRequired = error else {
                preconditionFailure("expected authenticationRequired, got \(error)")
            }
        }
    }

    private static func testSessionNewAuthErrorTriggersAuthenticationRequired(server: URL, tempDir: URL) async throws {
        let client = GeminiTranslationClient(configuration: .init(
            executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: [server.path],
            environment: ["FAKE_AGY_MODE": "auth_error"],
            requestTimeout: 5,
            translationTimeout: 5,
            prewarmEnabled: false
        ))
        defer { Task { await client.disconnect() } }

        do {
            try await client.connect(forceRefresh: true)
            preconditionFailure("auth error must throw authenticationRequired")
        } catch let error as GeminiTranslationClient.ClientError {
            guard case .authenticationRequired = error else {
                preconditionFailure("expected authenticationRequired, got \(error)")
            }
        }
    }

    private static func testCancellationSendsSessionCancel(server: URL, tempDir: URL) async throws {
        let logURL = tempDir.appendingPathComponent("cancel.jsonl")
        let client = GeminiTranslationClient(configuration: .init(
            executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: [server.path],
            environment: [
                "FAKE_AGY_MODE": "slow_cancel",
                "FAKE_AGY_LOG": logURL.path
            ],
            requestTimeout: 5,
            translationTimeout: 10,
            prewarmEnabled: false
        ))
        defer { Task { await client.disconnect() } }

        try await client.connect(forceRefresh: true)
        let task = Task {
            try await client.translate(
                text: "Cancel me",
                source: "English",
                target: "Korean",
                model: "gemini-4-hydrogen-low"
            )
        }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        do {
            _ = try await task.value
            preconditionFailure("cancelled task must throw")
        } catch is CancellationError {
            // expected
        }
        try await Task.sleep(for: .milliseconds(150))
        let events = try readLogEvents(at: logURL)
        let sawCancel = events.contains { event in
            if let msg = event["msg"] as? [String: Any], (msg["method"] as? String) == "session/cancel" {
                return true
            }
            return false
        }
        precondition(sawCancel, "cancellation must send session/cancel notification")
    }

    private static func testExecutableResolver() async throws {
        let oldPath = "/opt/homebrew/bin/agy"
        let newPath = "/Users/tester/.local/bin/agy"
        let customPath = "/custom/bin/agy"

        let resolver = GeminiTranslationClient.ExecutableResolver(inputs: .init(
            environment: ["PATH": "/usr/bin"],
            homeDirectory: "/Users/tester",
            userExecutablePath: { nil },
            isExecutableFile: { $0 == oldPath || $0 == newPath },
            probeVersion: { url, _ in
                if url.path == oldPath { return .version(.init("1.4.9")!) }
                if url.path == newPath { return .version(.init("1.5.30")!) }
                return .failed("not found")
            }
        ))

        let resolved = try await resolver.resolve()
        precondition(resolved.executable.path == newPath)
        precondition(resolved.version == .init("1.5.30")!)
        precondition(resolved.source == .installLocation)

        let unsupportedResolver = GeminiTranslationClient.ExecutableResolver(inputs: .init(
            environment: [:],
            homeDirectory: "/Users/tester",
            userExecutablePath: { nil },
            isExecutableFile: { $0 == oldPath },
            probeVersion: { _, _ in .version(.init("1.4.9")!) }
        ))
        do {
            _ = try await unsupportedResolver.resolve()
            preconditionFailure("version below minimum must throw executableUnsupported")
        } catch let error as GeminiTranslationClient.ClientError {
            guard case .executableUnsupported = error else {
                preconditionFailure("expected executableUnsupported, got \(error)")
            }
        }

        let userResolver = GeminiTranslationClient.ExecutableResolver(inputs: .init(
            environment: ["AGY_EXECUTABLE": newPath],
            homeDirectory: "/Users/tester",
            userExecutablePath: { customPath },
            isExecutableFile: { $0 == customPath || $0 == newPath },
            probeVersion: { url, _ in
                if url.path == customPath { return .version(.init("1.5.29")!) }
                return .version(.init("1.5.30")!)
            }
        ))
        let userResolved = try await userResolver.resolve()
        precondition(userResolved.executable.path == customPath)
        precondition(userResolved.source == .userSpecified)
    }
}
