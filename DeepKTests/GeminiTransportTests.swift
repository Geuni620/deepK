import Foundation
import Darwin

private final class SynchronizedBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ value: T) {
        self.value = value
    }

    func update(_ body: (inout T) -> Void) {
        lock.withLock { body(&value) }
    }

    func get() -> T {
        lock.withLock { value }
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
import threading
import time

mode = os.environ.get("FAKE_AGY_MODE", "ok")
log_path = os.environ.get("FAKE_AGY_LOG")
stdout_lock = threading.Lock()

def log(event):
    if not log_path:
        return
    with open(log_path, "a", encoding="utf-8") as handle:
        handle.write(json.dumps(event, ensure_ascii=False) + "\n")

def send(obj):
    with stdout_lock:
        sys.stdout.write(json.dumps(obj, ensure_ascii=False) + "\n")
        sys.stdout.flush()

process_started_at = time.time()
cwd = os.getcwd()
cwd_mode = oct(os.stat(cwd).st_mode & 0o777)

log({
    "event": "startup",
    "argv": sys.argv[1:],
    "cwd": cwd,
    "cwd_mode": cwd_mode,
    "env": {
        "NO_BROWSER": os.environ.get("NO_BROWSER"),
        "GEMINI_API_KEY": os.environ.get("GEMINI_API_KEY"),
        "GOOGLE_API_KEY": os.environ.get("GOOGLE_API_KEY"),
        "GOOGLE_GENAI_USE_VERTEXAI": os.environ.get("GOOGLE_GENAI_USE_VERTEXAI"),
        "GOOGLE_APPLICATION_CREDENTIALS": os.environ.get("GOOGLE_APPLICATION_CREDENTIALS"),
        "AGY_ADC_AUTH": os.environ.get("AGY_ADC_AUTH"),
        "AGY_LLM_GATEWAY_API_KEY": os.environ.get("AGY_LLM_GATEWAY_API_KEY"),
        "CLOUDSDK_CORE_PROJECT": os.environ.get("CLOUDSDK_CORE_PROJECT"),
        "OTEL_EXPORTER_OTLP_ENDPOINT": os.environ.get("OTEL_EXPORTER_OTLP_ENDPOINT"),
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
        if mode == "malformed_error":
            send({"jsonrpc": "2.0", "id": req_id, "error": "not-an-object"})
            continue
        if mode == "missing_result":
            send({"jsonrpc": "2.0", "id": req_id})
            continue
        send({
            "jsonrpc": "2.0",
            "id": req_id,
            "result": {
                "protocolVersion": 1,
                "hugeNumber": 1e20,
                "agentInfo": {"name": "Antigravity ACP Server", "version": "1.5.29"},
                "authMethods": [{"id": "oauth-personal", "name": "Continue with Google"}],
                "agentCapabilities": {"loadSession": True, "sessionCapabilities": {"close": {}}},
            },
        })
    elif method == "session/new":
        # stale_auth_new: 세션을 열 때 낡은 토큰이 드러나는 경우다(대기 세션이 없을 때의 번역·연결 확인).
        stale_file = os.environ.get("FAKE_AGY_STALE_FILE")
        if mode == "stale_auth_new" and stale_file and os.path.exists(stale_file) \
                and os.path.getmtime(stale_file) >= process_started_at:
            send({"jsonrpc": "2.0", "id": req_id, "error": {"code": -32000, "message": "Authentication required"}})
            continue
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
        tier_meta = {"antigravity": {"tier": {"name": "Google AI Ultra", "id": "g1-ultra-lite-tier"}}}
        if mode == "paygo_tier":
            tier_meta = {"antigravity": {"tier": {"name": "Business PAYGO", "id": "agy-business-paygo-tier"}}}
        elif mode == "missing_tier":
            tier_meta = {}
        current_mode = "auto" if mode == "auto_mode" else "default"
        send({
            "jsonrpc": "2.0",
            "id": req_id,
            "result": {
                "sessionId": sid,
                "modes": {"currentModeId": current_mode},
                "models": {
                    "currentModelId": "gemini-4-neon-high",
                    "availableModels": [
                        {"modelId": "auto", "name": "Auto"},
                        {"modelId": "gemini-4-neon-high", "name": "Gemini 4 Neon (High)"},
                        {"modelId": "gemini-4-carbon-low", "name": "Gemini 4 Carbon (Low)"},
                        {"modelId": "gemini-4-helium-low", "name": "gemini-4-helium-low"},
                        {"modelId": "gemini-4-hydrogen-low", "name": "Gemini 4 Hydrogen (Low)"},
                        {"modelId": "gemini-pro-orchestrator-neon", "name": "Orchestrator (Neon)"},
                        {"modelId": "claude-sonnet-5-5-low", "name": "Claude Sonnet 5.5 (Low)"},
                    ],
                },
                "_meta": tier_meta,
            },
        })
    elif method == "session/set_mode":
        send({"jsonrpc": "2.0", "id": req_id, "result": {}})
    elif method == "session/set_model":
        stale_file = os.environ.get("FAKE_AGY_STALE_FILE")
        if mode == "stale_auth_set_model" and stale_file and os.path.exists(stale_file) \
                and os.path.getmtime(stale_file) >= process_started_at:
            send({"jsonrpc": "2.0", "id": req_id, "error": {"code": -32000, "message": "Authentication required"}})
            continue
        sid = params["sessionId"]
        active_models[sid] = params["modelId"]
        send({"jsonrpc": "2.0", "id": req_id, "result": {}})
    elif method == "session/close":
        close_delay = os.environ.get("FAKE_AGY_CLOSE_DELAY")
        if close_delay:
            delay = float(close_delay)
            delayed_id = req_id
            threading.Thread(
                target=lambda: (time.sleep(delay), send({"jsonrpc": "2.0", "id": delayed_id, "result": {}})),
                daemon=True,
            ).start()
        else:
            send({"jsonrpc": "2.0", "id": req_id, "result": {}})
    elif method == "session/cancel":
        log({"event": "cancelled", "sessionId": params.get("sessionId")})
    elif method == "session/prompt":
        sid = params["sessionId"]
        prompt_text = params["prompt"][0]["text"]
        log({"event": "prompt_received", "sessionId": sid, "prompt": prompt_text})

        # stale_auth: 표시 파일이 이 프로세스보다 나중에 생겼으면 메모리의 토큰이 낡은 것이다.
        stale_file = os.environ.get("FAKE_AGY_STALE_FILE")
        if mode == "stale_auth" and stale_file and os.path.exists(stale_file) \
                and os.path.getmtime(stale_file) >= process_started_at:
            send({"jsonrpc": "2.0", "id": req_id, "error": {"code": -32000, "message": "Authentication required"}})
            continue

        if mode == "crash_on_prompt":
            marker = os.environ.get("FAKE_AGY_CRASH_ONCE_MARKER")
            if marker and not os.path.exists(marker):
                open(marker, "w").write("crashed")
                sys.exit(2)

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
            # 빈 reset 청크로 UI 초기화 전달 검증
            send({
                "jsonrpc": "2.0",
                "method": "session/update",
                "params": {
                    "sessionId": sid,
                    "update": {
                        "sessionUpdate": "agent_message_chunk",
                        "content": {"type": "text", "text": ""},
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
                        "content": {"type": "text", "text": "안녕하세요"},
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
            # permission reply와 즉시 session/cancel 수신 대기
            saw_cancel = False
            perm_reply = None
            deadline = time.monotonic() + 2.0
            while time.monotonic() < deadline and not (perm_reply and saw_cancel):
                ready, _, _ = select.select([sys.stdin], [], [], 0.05)
                if ready:
                    nl = sys.stdin.readline().strip()
                    if nl:
                        m = json.loads(nl)
                        if m.get("id") == 999:
                            perm_reply = m
                            log({"event": "perm_reply", "msg": m})
                        elif m.get("method") == "session/cancel":
                            saw_cancel = True
                            log({"event": "cancelled", "sessionId": m.get("params", {}).get("sessionId")})
            # 위반 이후 청크는 UI(onPartialText)로 유출되면 안 된다.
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
            send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "cancelled" if saw_cancel else "end_turn"}})
        elif mode == "tool_call_notification":
            send({
                "jsonrpc": "2.0",
                "method": "session/update",
                "params": {
                    "sessionId": sid,
                    "update": {
                        "sessionUpdate": "tool_call",
                        "title": "read_file",
                    },
                },
            })
            # 클라이언트가 즉시 session/cancel을 보내는지 대기
            deadline = time.monotonic() + 2.0
            while time.monotonic() < deadline:
                ready, _, _ = select.select([sys.stdin], [], [], 0.05)
                if ready:
                    nl = sys.stdin.readline().strip()
                    if nl:
                        m = json.loads(nl)
                        log({"event": "rx_after_tool_call", "msg": m})
                        if m.get("method") == "session/cancel":
                            break
            send({
                "jsonrpc": "2.0",
                "method": "session/update",
                "params": {
                    "sessionId": sid,
                    "update": {
                        "sessionUpdate": "agent_message_chunk",
                        "content": {"type": "text", "text": "유출 금지"},
                    },
                },
            })
            send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "cancelled"}})
        elif mode == "fs_server_request":
            send({
                "jsonrpc": "2.0",
                "id": 777,
                "method": "fs/read_text_file",
                "params": {"sessionId": sid, "path": "/etc/hosts"},
            })
            deadline = time.monotonic() + 2.0
            got_err = False
            got_cancel = False
            while time.monotonic() < deadline and not (got_err and got_cancel):
                ready, _, _ = select.select([sys.stdin], [], [], 0.05)
                if ready:
                    nl = sys.stdin.readline().strip()
                    if nl:
                        m = json.loads(nl)
                        log({"event": "rx_after_fs", "msg": m})
                        if m.get("id") == 777:
                            got_err = True
                        elif m.get("method") == "session/cancel":
                            got_cancel = True
            send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "cancelled"}})
        elif mode == "null_id_notification":
            # id: null이 붙은 JSON-RPC 알림도 정상 알림으로 처리되어야 한다.
            send({
                "jsonrpc": "2.0",
                "id": None,
                "method": "session/update",
                "params": {
                    "sessionId": sid,
                    "update": {
                        "sessionUpdate": "agent_message_chunk",
                        "content": {"type": "text", "text": "널 아이디 알림 성공"},
                    },
                },
            })
            send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "end_turn"}})
        elif mode in ("slow_cancel", "timeout_cancel"):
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
            if "Translate the independent image text blocks" in prompt_text:
                chunks = ["<r1>이미지 번역</r1>"]
            elif "numbered tags such as <a1>" in prompt_text:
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

        try await testIsolationModelsPrewarmAndStreaming(server: server, tempDir: tempDir)
        try await testAutoModeForcedToDefault(server: server, tempDir: tempDir)
        try await testPaygoAndMissingTierRejected(server: server, tempDir: tempDir)
        try await testRetryResetAndEmptyResetStreaming(server: server, tempDir: tempDir)
        try await testToolViolationsImmediateCancelAndNoStreamingLeak(server: server, tempDir: tempDir)
        try await testProtocolEdgeCases(server: server, tempDir: tempDir)
        try await testAuthErrors(server: server, tempDir: tempDir)
        try await testStaleTokenRecoversOnFreshProcess(server: server, tempDir: tempDir)
        try await testStaleSessionOpenRecoversOnFreshProcess(server: server, tempDir: tempDir)
        try await testStaleSetModelRecoversOnFreshProcess(server: server, tempDir: tempDir)
        try await testDelayedSessionCloseDoesNotBlockStaleRestart(server: server, tempDir: tempDir)
        try await testLoginCommandUsesTheTranslationCLI(server: server, tempDir: tempDir)
        try await testCrashImmediateFailureCleanupAndReconnect(server: server, tempDir: tempDir)
        try await testTimeoutSendsSessionCancel(server: server, tempDir: tempDir)
        try await testCancellationSendsSessionCancel(server: server, tempDir: tempDir)
        try await testExecutableResolverAndRealProbe(tempDir: tempDir)
        try await testExecutableNilIsolationSweepAndCleanup(server: server, tempDir: tempDir)
        try testStaleCLIDirectorySweep(tempDir: tempDir)

        print("GeminiTransportTests passed")
    }

    private static func testIsolationModelsPrewarmAndStreaming(server: URL, tempDir: URL) async throws {
        let logURL = tempDir.appendingPathComponent("ok.jsonl")
        let client = GeminiTranslationClient(configuration: .init(
            executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: [server.path],
            environment: [
                "FAKE_AGY_MODE": "ok",
                "FAKE_AGY_LOG": logURL.path,
                "GEMINI_API_KEY": "secret-should-be-stripped",
                "GOOGLE_API_KEY": "secret-should-be-stripped",
                "GOOGLE_GENAI_USE_VERTEXAI": "true",
                "GOOGLE_APPLICATION_CREDENTIALS": "/tmp/fake-creds.json",
                "AGY_ADC_AUTH": "1",
                "AGY_LLM_GATEWAY_API_KEY": "gateway-secret",
                "CLOUDSDK_CORE_PROJECT": "proj-1",
                "OTEL_EXPORTER_OTLP_ENDPOINT": "https://example.invalid"
            ],
            requestTimeout: 10,
            translationTimeout: 10,
            // modelCacheTTL이 0이어도 이미 준비된 대기 세션(600s)이 폐기되지 않아야 한다.
            modelCacheTTL: 0,
            prewarmEnabled: true
        ))

        // prewarmModel == nil 상태에서 connect()는 대기 세션을 유지하지 않고 즉시 닫아야 한다.
        try await client.connect(forceRefresh: true)
        let tier = await client.currentAccount
        precondition(tier == "Google AI Ultra", "expected tier label from _meta, got \(String(describing: tier))")
        let preparedBeforeSelect = await client.hasPreparedSession
        precondition(!preparedBeforeSelect, "connect without prewarmModel must not hold a standby session")

        // prewarmModel 지정 후 connect(forceRefresh: true)하면 대기 세션이 준비되고,
        // listModels(forceRefresh: false)는 중복 session/new 없이 캐시를 반환해야 한다.
        await client.setPrewarm(model: "gemini-4-hydrogen-low", generation: 1)
        try await Task.sleep(for: .milliseconds(150))
        let hasPrepared = await client.hasPreparedSession
        precondition(hasPrepared, "setPrewarm should prepare a standby session")

        let models = try await client.listModels(forceRefresh: true)
        precondition(
            models.map(\.model) == ["gemini-4-hydrogen-low", "gemini-4-neon-high", "gemini-4-carbon-low", "gemini-4-helium-low"],
            "non-Gemini, orchestrator, and auto models must be filtered and default placed first: \(models)"
        )
        let helium = models.first(where: { $0.model == "gemini-4-helium-low" })
        precondition(helium?.displayName == "Gemini 4 Helium (Low)", "expected Helium displayName, got \(String(describing: helium?.displayName))")

        do {
            _ = try await client.translate(text: "Hello", source: "English", target: "Korean", model: "claude-sonnet-5-5-low")
            preconditionFailure("excluded model must throw")
        } catch let error as GeminiTranslationClient.ClientError {
            precondition(error == .modelUnavailable("claude-sonnet-5-5-low"))
        }

        // 대기 세션 재사용 확인
        try await Task.sleep(for: .milliseconds(150))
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
        precondition(timing?.usedPreparedSession == true, "valid standby session must be reused even when modelCacheTTL is 0")

        // 비동어반복 검증: plain 원문에 imageRegionMarkup/inlineMarkup 지시문이 실제로 들어가는지 서버가 판정한다.
        let imageResult = try await client.translate(
            text: "plain text without tags",
            source: "English",
            target: "Korean",
            model: "gemini-4-hydrogen-low",
            imageRegionMarkup: true
        )
        precondition(imageResult == "<r1>이미지 번역</r1>", "imageRegionMarkup instructions must be emitted in prompt")

        let inlineResult = try await client.translate(
            text: "plain text without markup",
            source: "English",
            target: "Korean",
            model: "gemini-4-hydrogen-low",
            inlineMarkup: true
        )
        precondition(inlineResult == "<a1>링크</a1>와 `code`", "inlineMarkup instructions must be emitted in prompt")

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
        if let cliDirIdx = argv.firstIndex(of: "--cli_dir_name"), cliDirIdx + 1 < argv.count {
            let cliDirValue = argv[cliDirIdx + 1]
            let prefix = "deepk-translation-"
            precondition(cliDirValue.hasPrefix(prefix), "unexpected --cli_dir_name prefix: \(cliDirValue)")
            let suffix = String(cliDirValue.dropFirst(prefix.count))
            precondition(UUID(uuidString: suffix) != nil, "--cli_dir_name suffix must be a valid UUID: \(cliDirValue)")
        } else {
            preconditionFailure("missing --cli_dir_name flag")
        }
        precondition(
            !argv.contains {
                $0 == "--app-data-dir" || $0.hasPrefix("--app-data-dir=")
                    || $0 == "--app_data_dir" || $0.hasPrefix("--app_data_dir=")
            },
            "--app-data-dir/--app_data_dir must not override agy login credentials"
        )
        precondition(argv.contains("--log-file"))

        let cwd = startup["cwd"] as? String ?? ""
        precondition(cwd.contains("deepK-gemini-"), "expected isolated temp cwd, got \(cwd)")
        precondition((startup["cwd_mode"] as? String) == "0o700", "isolated cwd must be 0700")
        precondition(!FileManager.default.fileExists(atPath: cwd), "isolated cwd must be removed on disconnect")

        let env = startup["env"] as? [String: Any] ?? [:]
        precondition((env["NO_BROWSER"] as? String) == "true")
        for blocked in [
            "GEMINI_API_KEY", "GOOGLE_API_KEY", "GOOGLE_GENAI_USE_VERTEXAI",
            "GOOGLE_APPLICATION_CREDENTIALS", "AGY_ADC_AUTH", "AGY_LLM_GATEWAY_API_KEY",
            "CLOUDSDK_CORE_PROJECT", "OTEL_EXPORTER_OTLP_ENDPOINT"
        ] {
            precondition(env[blocked] is NSNull || env[blocked] == nil, "\(blocked) must be stripped")
        }

        let methods = events.compactMap { ($0["msg"] as? [String: Any])?["method"] as? String }
        precondition(methods.contains("session/set_model"))
        precondition(methods.contains("session/close"))
    }

    private static func testAutoModeForcedToDefault(server: URL, tempDir: URL) async throws {
        let logURL = tempDir.appendingPathComponent("automode.jsonl")
        let client = GeminiTranslationClient(configuration: .init(
            executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: [server.path],
            environment: ["FAKE_AGY_MODE": "auto_mode", "FAKE_AGY_LOG": logURL.path],
            requestTimeout: 10,
            translationTimeout: 10,
            prewarmEnabled: false
        ))
        try await client.connect(forceRefresh: true)
        await client.disconnect()

        let events = try readLogEvents(at: logURL)
        let setModeCalls = events.compactMap { $0["msg"] as? [String: Any] }
            .filter { ($0["method"] as? String) == "session/set_mode" }
        precondition(!setModeCalls.isEmpty, "auto approval mode must trigger session/set_mode")
        let modeID = (setModeCalls.first?["params"] as? [String: Any])?["modeId"] as? String
        precondition(modeID == "default")
    }

    private static func testPaygoAndMissingTierRejected(server: URL, tempDir: URL) async throws {
        for mode in ["paygo_tier", "missing_tier"] {
            let client = GeminiTranslationClient(configuration: .init(
                executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                arguments: [server.path],
                environment: ["FAKE_AGY_MODE": mode],
                requestTimeout: 5,
                translationTimeout: 5,
                prewarmEnabled: false
            ))
            do {
                try await client.connect(forceRefresh: true)
                await client.disconnect()
                preconditionFailure("\(mode) must fail closed with authenticationRequired")
            } catch let error as GeminiTranslationClient.ClientError {
                await client.disconnect()
                guard case .authenticationRequired = error else {
                    preconditionFailure("\(mode): expected authenticationRequired, got \(error)")
                }
            }
        }
    }

    private static func testRetryResetAndEmptyResetStreaming(server: URL, tempDir: URL) async throws {
        let client = GeminiTranslationClient(configuration: .init(
            executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: [server.path],
            environment: ["FAKE_AGY_MODE": "retry_reset"],
            requestTimeout: 10,
            translationTimeout: 10,
            prewarmEnabled: false
        ))
        let resets = SynchronizedBox<Int>(0)
        let partials = SynchronizedBox<[String]>([])
        let result = try await client.translate(
            text: "Hello world",
            source: "English",
            target: "Korean",
            model: "gemini-4-hydrogen-low",
            onStreamingReset: { resets.update { $0 += 1 } },
            onPartialText: { snapshot in partials.update { $0.append(snapshot) } }
        )
        await client.disconnect()
        precondition(result == "안녕하세요 세계", "retry reset must discard pre-retry text, got: \(result)")
        precondition(resets.get() == 1, "onStreamingReset must fire on _meta.reset")
        precondition(partials.get() == ["잘못된 앞부분", "", "안녕하세요", "안녕하세요 세계"], "unexpected partials: \(partials.get())")
    }

    private static func testToolViolationsImmediateCancelAndNoStreamingLeak(server: URL, tempDir: URL) async throws {
        // 1) session/request_permission
        do {
            let logURL = tempDir.appendingPathComponent("perm.jsonl")
            let client = GeminiTranslationClient(configuration: .init(
                executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                arguments: [server.path],
                environment: ["FAKE_AGY_MODE": "permission_request", "FAKE_AGY_LOG": logURL.path],
                requestTimeout: 10,
                translationTimeout: 10,
                prewarmEnabled: false
            ))
            let leakedPartials = SynchronizedBox<[String]>([])
            do {
                _ = try await client.translate(
                    text: "Run ls",
                    source: "English",
                    target: "Korean",
                    model: "gemini-4-hydrogen-low",
                    onPartialText: { snapshot in leakedPartials.update { $0.append(snapshot) } }
                )
                await client.disconnect()
                preconditionFailure("permission request must fail with toolsEnabled")
            } catch let error as GeminiTranslationClient.ClientError {
                await client.disconnect()
                guard case let .toolsEnabled(tool) = error else {
                    preconditionFailure("expected toolsEnabled, got \(error)")
                }
                precondition(tool == "run_command")
            }
            precondition(leakedPartials.get().isEmpty, "post-violation text must not stream to UI: \(leakedPartials.get())")
            let events = try readLogEvents(at: logURL)
            let permReply = events.first(where: { ($0["event"] as? String) == "perm_reply" })?["msg"] as? [String: Any]
            let outcome = ((permReply?["result"] as? [String: Any])?["outcome"] as? [String: Any])?["outcome"] as? String
            precondition(outcome == "cancelled", "permission request must be cancelled immediately")
            let sawCancel = events.contains { ($0["event"] as? String) == "cancelled" }
            precondition(sawCancel, "permission request must immediately send session/cancel")
        }

        // 2) tool_call notification
        do {
            let logURL = tempDir.appendingPathComponent("toolcall.jsonl")
            let client = GeminiTranslationClient(configuration: .init(
                executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                arguments: [server.path],
                environment: ["FAKE_AGY_MODE": "tool_call_notification", "FAKE_AGY_LOG": logURL.path],
                requestTimeout: 10,
                translationTimeout: 10,
                prewarmEnabled: false
            ))
            let leakedPartials = SynchronizedBox<[String]>([])
            do {
                _ = try await client.translate(
                    text: "Read file",
                    source: "English",
                    target: "Korean",
                    model: "gemini-4-hydrogen-low",
                    onPartialText: { snapshot in leakedPartials.update { $0.append(snapshot) } }
                )
                await client.disconnect()
                preconditionFailure("tool_call must fail with toolsEnabled")
            } catch let error as GeminiTranslationClient.ClientError {
                await client.disconnect()
                guard case let .toolsEnabled(tool) = error else {
                    preconditionFailure("expected toolsEnabled, got \(error)")
                }
                precondition(tool == "read_file")
            }
            precondition(leakedPartials.get().isEmpty, "post-tool_call text must not stream to UI")
            let events = try readLogEvents(at: logURL)
            let sawCancel = events.contains { (($0["msg"] as? [String: Any])?["method"] as? String) == "session/cancel" }
            precondition(sawCancel, "tool_call must immediately send session/cancel")
        }

        // 3) fs/* server-initiated request
        do {
            let logURL = tempDir.appendingPathComponent("fsreq.jsonl")
            let client = GeminiTranslationClient(configuration: .init(
                executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                arguments: [server.path],
                environment: ["FAKE_AGY_MODE": "fs_server_request", "FAKE_AGY_LOG": logURL.path],
                requestTimeout: 10,
                translationTimeout: 10,
                prewarmEnabled: false
            ))
            do {
                _ = try await client.translate(
                    text: "Read hosts",
                    source: "English",
                    target: "Korean",
                    model: "gemini-4-hydrogen-low"
                )
                await client.disconnect()
                preconditionFailure("fs/* request must fail with toolsEnabled")
            } catch let error as GeminiTranslationClient.ClientError {
                await client.disconnect()
                guard case let .toolsEnabled(tool) = error else {
                    preconditionFailure("expected toolsEnabled, got \(error)")
                }
                precondition(tool == "fs/read_text_file")
            }
        }
    }

    private static func testProtocolEdgeCases(server: URL, tempDir: URL) async throws {
        // 1) id: null notification must still be treated as notification
        do {
            let client = GeminiTranslationClient(configuration: .init(
                executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                arguments: [server.path],
                environment: ["FAKE_AGY_MODE": "null_id_notification"],
                requestTimeout: 10,
                translationTimeout: 10,
                prewarmEnabled: false
            ))
            let out = try await client.translate(
                text: "Test null id",
                source: "English",
                target: "Korean",
                model: "gemini-4-hydrogen-low"
            )
            await client.disconnect()
            precondition(out == "널 아이디 알림 성공")
        }

        // 2) non-object error and missing result must fail with malformedResponse
        for mode in ["malformed_error", "missing_result"] {
            let client = GeminiTranslationClient(configuration: .init(
                executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                arguments: [server.path],
                environment: ["FAKE_AGY_MODE": mode],
                requestTimeout: 5,
                translationTimeout: 5,
                prewarmEnabled: false
            ))
            do {
                try await client.connect(forceRefresh: true)
                await client.disconnect()
                preconditionFailure("\(mode) must throw malformedResponse")
            } catch let error as GeminiTranslationClient.ClientError {
                await client.disconnect()
                guard case .malformedResponse = error else {
                    preconditionFailure("\(mode): expected malformedResponse, got \(error)")
                }
            }
        }
    }

    private static func testAuthErrors(server: URL, tempDir: URL) async throws {
        for mode in ["oauth_prompt", "auth_error"] {
            let client = GeminiTranslationClient(configuration: .init(
                executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
                arguments: [server.path],
                environment: ["FAKE_AGY_MODE": mode],
                requestTimeout: 5,
                translationTimeout: 5,
                prewarmEnabled: false
            ))
            do {
                try await client.connect(forceRefresh: true)
                await client.disconnect()
                preconditionFailure("\(mode) must throw authenticationRequired")
            } catch let error as GeminiTranslationClient.ClientError {
                await client.disconnect()
                guard case .authenticationRequired = error else {
                    preconditionFailure("\(mode): expected authenticationRequired, got \(error)")
                }
            }
        }
    }

    /// 연결돼 있던 ACP 프로세스의 토큰이 낡으면 새 프로세스로 한 번 다시 보내 번역을 마친다.
    /// 새 프로세스에서도 인증 오류면 다시 보내지 않고 로그인 필요로 알린다.
    /// 세션을 여는 단계(session/new)의 인증 오류도 낡은 토큰으로 보고 새 프로세스에서 한 번 다시 보낸다.
    /// 한 번도 확인하지 않은 계정의 인증 오류는 다시 보내지 않는다.
    private static func testStaleSessionOpenRecoversOnFreshProcess(server: URL, tempDir: URL) async throws {
        let logURL = tempDir.appendingPathComponent("stale-new.jsonl")
        let staleFile = tempDir.appendingPathComponent("stale-new-token")
        let client = GeminiTranslationClient(configuration: .init(
            executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: [server.path],
            environment: ["FAKE_AGY_MODE": "stale_auth_new", "FAKE_AGY_LOG": logURL.path, "FAKE_AGY_STALE_FILE": staleFile.path],
            requestTimeout: 10,
            translationTimeout: 10,
            prewarmEnabled: false
        ))
        let first = try await client.translate(text: "First", source: "English", target: "Korean", model: "gemini-4-hydrogen-low")
        precondition(first == "[gemini-4-hydrogen-low] 번역 결과", "the first translation should use the live login")
        try Data().write(to: staleFile)
        let second = try await client.translate(text: "Second", source: "English", target: "Korean", model: "gemini-4-hydrogen-low")
        precondition(second == "[gemini-4-hydrogen-low] 번역 결과", "a stale token at session/new must recover on a fresh ACP process")
        await client.disconnect()
        let startups = try readLogEvents(at: logURL).filter { ($0["event"] as? String) == "startup" }.count
        precondition(startups == 2, "session/new auth errors must restart the ACP process once, got \(startups)")

        let neverLogURL = tempDir.appendingPathComponent("never-verified.jsonl")
        let neverVerified = GeminiTranslationClient(configuration: .init(
            executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: [server.path],
            environment: ["FAKE_AGY_MODE": "auth_error", "FAKE_AGY_LOG": neverLogURL.path],
            requestTimeout: 10,
            translationTimeout: 10,
            prewarmEnabled: false
        ))
        do {
            _ = try await neverVerified.translate(text: "Hello", source: "English", target: "Korean", model: "gemini-4-hydrogen-low")
            await neverVerified.disconnect()
            preconditionFailure("a logged-out account must not translate")
        } catch GeminiTranslationClient.ClientError.authenticationRequired {
        }
        await neverVerified.disconnect()
        let neverStartups = try readLogEvents(at: neverLogURL).filter { ($0["event"] as? String) == "startup" }.count
        precondition(neverStartups == 1, "an account that was never verified must not be retried, got \(neverStartups)")
    }

    /// '다시 로그인'은 번역에 쓰는 것과 같은 agy로 `login`을 실행해야 한다. 지정 경로가 잘못되면 PATH로 우회하지 않고 실패한다.
    private static func testLoginCommandUsesTheTranslationCLI(server: URL, tempDir: URL) async throws {
        let client = GeminiTranslationClient(configuration: .init(
            executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: [server.path],
            environment: ["FAKE_AGY_MODE": "normal", "FAKE_AGY_LOG": tempDir.appendingPathComponent("login-command.jsonl").path],
            prewarmEnabled: false
        ))
        let command = try await client.loginCommand()
        precondition(command.first == "/usr/bin/python3" && command.last == "login" && command.contains(server.path),
                     "the login command must use the translation executable: \(command)")
        await client.disconnect()

        let invalid = GeminiTranslationClient(configuration: .init(
            prewarmEnabled: false,
            userExecutablePathProvider: { "/nonexistent/custom/agy" }
        ))
        do {
            let fallback = try await invalid.loginCommand()
            preconditionFailure("invalid configured agy must throw instead of returning \(fallback)")
        } catch GeminiTranslationClient.ClientError.configuredExecutableInvalid {
        }
        await invalid.disconnect()
    }

    /// 모델 전환(`session/set_model`)에서 낡은 토큰 인증 오류가 나도 새 ACP 프로세스로 한 번 회복해야 한다.
    private static func testStaleSetModelRecoversOnFreshProcess(server: URL, tempDir: URL) async throws {
        let logURL = tempDir.appendingPathComponent("stale-set-model.jsonl")
        let staleFile = tempDir.appendingPathComponent("stale-set-model-token")
        let client = GeminiTranslationClient(configuration: .init(
            executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: [server.path],
            environment: ["FAKE_AGY_MODE": "stale_auth_set_model", "FAKE_AGY_LOG": logURL.path, "FAKE_AGY_STALE_FILE": staleFile.path],
            requestTimeout: 10,
            translationTimeout: 10,
            prewarmEnabled: false
        ))
        let first = try await client.translate(text: "First", source: "English", target: "Korean", model: "gemini-4-neon-high")
        precondition(first == "[gemini-4-neon-high] 번역 결과", "the first translation should use the default model")
        try Data().write(to: staleFile)
        let second = try await client.translate(text: "Second", source: "English", target: "Korean", model: "gemini-4-hydrogen-low")
        precondition(second == "[gemini-4-hydrogen-low] 번역 결과", "stale auth at session/set_model must recover on a fresh ACP process")
        await client.disconnect()
        let startups = try readLogEvents(at: logURL).filter { ($0["event"] as? String) == "startup" }.count
        precondition(startups == 2, "session/set_model auth errors must restart the ACP process once, got \(startups)")
    }

    /// 직전 번역의 best-effort `session/close`가 응답을 기다려도 낡은 토큰 재시작을 막지 않는다.
    private static func testDelayedSessionCloseDoesNotBlockStaleRestart(server: URL, tempDir: URL) async throws {
        let logURL = tempDir.appendingPathComponent("delayed-close.jsonl")
        let staleFile = tempDir.appendingPathComponent("delayed-close-stale")
        let client = GeminiTranslationClient(configuration: .init(
            executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: [server.path],
            environment: [
                "FAKE_AGY_MODE": "stale_auth",
                "FAKE_AGY_LOG": logURL.path,
                "FAKE_AGY_STALE_FILE": staleFile.path,
                "FAKE_AGY_CLOSE_DELAY": "1.5"
            ],
            requestTimeout: 10,
            translationTimeout: 10,
            prewarmEnabled: false
        ))
        let first = try await client.translate(text: "First", source: "English", target: "Korean", model: "gemini-4-hydrogen-low")
        precondition(first == "[gemini-4-hydrogen-low] 번역 결과", "the first translation should succeed")
        try Data().write(to: staleFile)
        try await Task.sleep(for: .milliseconds(100))
        let second = try await client.translate(text: "Second", source: "English", target: "Korean", model: "gemini-4-hydrogen-low")
        precondition(second == "[gemini-4-hydrogen-low] 번역 결과", "an in-flight session/close must not block stale-token recovery")
        await client.disconnect()
        let startups = try readLogEvents(at: logURL).filter { ($0["event"] as? String) == "startup" }.count
        precondition(startups == 2, "stale ACP process must restart while session/close is pending, got \(startups)")
    }

    private static func testStaleTokenRecoversOnFreshProcess(server: URL, tempDir: URL) async throws {
        let logURL = tempDir.appendingPathComponent("stale.jsonl")
        let staleFile = tempDir.appendingPathComponent("stale-token")
        let client = GeminiTranslationClient(configuration: .init(
            executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: [server.path],
            environment: ["FAKE_AGY_MODE": "stale_auth", "FAKE_AGY_LOG": logURL.path, "FAKE_AGY_STALE_FILE": staleFile.path],
            requestTimeout: 10,
            translationTimeout: 10,
            prewarmEnabled: false
        ))
        let first = try await client.translate(text: "First", source: "English", target: "Korean", model: "gemini-4-hydrogen-low")
        precondition(first == "[gemini-4-hydrogen-low] 번역 결과", "the first translation should use the live login")

        try Data().write(to: staleFile)
        let resets = SynchronizedBox(0)
        let second = try await client.translate(
            text: "Second", source: "English", target: "Korean", model: "gemini-4-hydrogen-low",
            onStreamingReset: { resets.update { $0 += 1 } }
        )
        precondition(second == "[gemini-4-hydrogen-low] 번역 결과", "a stale token must recover on a fresh ACP process")
        precondition(resets.get() == 1, "the retry must reset the partial stream once")
        var startups = try readLogEvents(at: logURL).filter { ($0["event"] as? String) == "startup" }.count
        precondition(startups == 2, "the retry must run on a fresh ACP process, got \(startups)")

        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(3600)], ofItemAtPath: staleFile.path)
        do {
            _ = try await client.translate(text: "Third", source: "English", target: "Korean", model: "gemini-4-hydrogen-low")
            await client.disconnect()
            preconditionFailure("an expired login must fail after one fresh retry")
        } catch let error as GeminiTranslationClient.ClientError {
            guard case .authenticationRequired = error else {
                await client.disconnect()
                preconditionFailure("expected authenticationRequired, got \(error)")
            }
        }
        await client.disconnect()
        let events = try readLogEvents(at: logURL)
        startups = events.filter { ($0["event"] as? String) == "startup" }.count
        let prompts = events.filter { ($0["event"] as? String) == "prompt_received" }.count
        precondition(startups == 3, "an expired login gets exactly one fresh process, got \(startups)")
        precondition(prompts == 5, "an expired login must be retried only once, got \(prompts) prompts")
    }

    private static func testCrashImmediateFailureCleanupAndReconnect(server: URL, tempDir: URL) async throws {
        let logURL = tempDir.appendingPathComponent("crash.jsonl")
        let marker = tempDir.appendingPathComponent("crashed-once")
        let client = GeminiTranslationClient(configuration: .init(
            executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: [server.path],
            environment: [
                "FAKE_AGY_MODE": "crash_on_prompt",
                "FAKE_AGY_LOG": logURL.path,
                "FAKE_AGY_CRASH_ONCE_MARKER": marker.path
            ],
            requestTimeout: 10,
            translationTimeout: 10,
            prewarmEnabled: false
        ))

        let start = ContinuousClock.now
        do {
            _ = try await client.translate(
                text: "Crash once",
                source: "English",
                target: "Korean",
                model: "gemini-4-hydrogen-low"
            )
            await client.disconnect()
            preconditionFailure("first call must fail on crash")
        } catch let error as GeminiTranslationClient.ClientError {
            let elapsed = start.duration(to: .now)
            precondition(elapsed < .seconds(5), "crash must fail promptly without waiting for 10s timeout: \(elapsed)")
            switch error {
            case .processTerminated, .notConnected: break
            default: preconditionFailure("expected processTerminated or notConnected, got \(error)")
            }
        }

        // 비정상 종료 시 첫 번째 임시 디렉터리가 삭제되었고, 다음 요청에서 깨끗하게 재연결되어 성공해야 한다.
        try await Task.sleep(for: .milliseconds(100))
        let eventsAfterCrash = try readLogEvents(at: logURL)
        let firstCwd = eventsAfterCrash.first(where: { ($0["event"] as? String) == "startup" })?["cwd"] as? String ?? ""
        precondition(!firstCwd.isEmpty && !FileManager.default.fileExists(atPath: firstCwd), "abnormal termination must clean up isolated cwd")

        let recovered = try await client.translate(
            text: "Recover after crash",
            source: "English",
            target: "Korean",
            model: "gemini-4-hydrogen-low"
        )
        await client.disconnect()
        precondition(recovered == "[gemini-4-hydrogen-low] 번역 결과", "reconnect after crash must succeed")
    }

    private static func testTimeoutSendsSessionCancel(server: URL, tempDir: URL) async throws {
        let logURL = tempDir.appendingPathComponent("timeout.jsonl")
        let client = GeminiTranslationClient(configuration: .init(
            executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: [server.path],
            environment: ["FAKE_AGY_MODE": "timeout_cancel", "FAKE_AGY_LOG": logURL.path],
            requestTimeout: 5,
            translationTimeout: 0.4,
            prewarmEnabled: false
        ))
        try await client.connect(forceRefresh: true)
        do {
            _ = try await client.translate(
                text: "Stall me",
                source: "English",
                target: "Korean",
                model: "gemini-4-hydrogen-low"
            )
            await client.disconnect()
            preconditionFailure("stalled prompt must time out")
        } catch let error as GeminiTranslationClient.ClientError {
            guard case .timeout = error else {
                await client.disconnect()
                preconditionFailure("expected timeout, got \(error)")
            }
        }
        try await Task.sleep(for: .milliseconds(150))
        await client.disconnect()
        let events = try readLogEvents(at: logURL)
        let sawCancel = events.contains { (($0["msg"] as? [String: Any])?["method"] as? String) == "session/cancel" }
        precondition(sawCancel, "timeout must send session/cancel notification")
    }

    private static func testCancellationSendsSessionCancel(server: URL, tempDir: URL) async throws {
        let logURL = tempDir.appendingPathComponent("cancel.jsonl")
        let client = GeminiTranslationClient(configuration: .init(
            executableURL: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: [server.path],
            environment: ["FAKE_AGY_MODE": "slow_cancel", "FAKE_AGY_LOG": logURL.path],
            requestTimeout: 5,
            translationTimeout: 10,
            prewarmEnabled: false
        ))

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
            await client.disconnect()
            preconditionFailure("cancelled task must throw")
        } catch is CancellationError {
            // expected
        }
        try await Task.sleep(for: .milliseconds(150))
        await client.disconnect()
        let events = try readLogEvents(at: logURL)
        let sawCancel = events.contains { (($0["msg"] as? [String: Any])?["method"] as? String) == "session/cancel" }
        precondition(sawCancel, "cancellation must send session/cancel notification")
    }

    private static func testExecutableResolverAndRealProbe(tempDir: URL) async throws {
        let oldPath = "/opt/homebrew/bin/agy"
        let newPath = "/Users/tester/.local/bin/agy"
        let customPath = "/custom/bin/agy"

        // 1) 버전 파싱 엄격성 및 검증 버전 상수
        precondition(GeminiTranslationClient.testedCLIVersion == "1.6.1")
        precondition(GeminiTranslationClient.ExecutableResolver.testedVersion.description == GeminiTranslationClient.testedCLIVersion)
        precondition(GeminiTranslationClient.ExecutableResolver.Version(versionOutput: "1.5.29") == .init("1.5.29"))
        precondition(GeminiTranslationClient.ExecutableResolver.Version(versionOutput: "agy 1.5.29\n") == .init("1.5.29"))
        precondition(GeminiTranslationClient.ExecutableResolver.Version(versionOutput: "Python 3.12.1") == nil)
        precondition(GeminiTranslationClient.ExecutableResolver.Version(versionOutput: "0.0.0") == nil)
        precondition(GeminiTranslationClient.ExecutableResolver.Version(versionOutput: "line1\n1.5.29") == nil)

        // 2) 우선순위·최소 버전·상대 경로 거부·revalidate 폴백
        let existsBox = SynchronizedBox<Set<String>>([oldPath, newPath])
        let resolver = GeminiTranslationClient.ExecutableResolver(inputs: .init(
            environment: ["PATH": ".:relative/dir:/usr/bin"],
            homeDirectory: "/Users/tester",
            userExecutablePath: { nil },
            isExecutableFile: { existsBox.get().contains($0) },
            probeVersion: { url, _ in
                if url.path == oldPath { return .version(.init("1.5.10")!) }
                if url.path == newPath { return .version(.init("1.5.30")!) }
                return .failed("not found")
            }
        ))

        let resolved = try await resolver.resolve()
        precondition(resolved.executable.path == newPath)
        precondition(resolved.version == .init("1.5.30")!)

        // newPath 제거 후 revalidate하면 oldPath로 폴백해야 한다.
        existsBox.update { $0.remove(newPath) }
        let revalidated = try await resolver.revalidate(resolved)
        precondition(revalidated.executable.path == oldPath)
        precondition(revalidated.version == .init("1.5.10")!)

        // 상대 사용자 경로 거부
        let relativeResolver = GeminiTranslationClient.ExecutableResolver(inputs: .init(
            environment: [:],
            homeDirectory: "/Users/tester",
            userExecutablePath: { "relative/agy" },
            isExecutableFile: { _ in true },
            probeVersion: { _, _ in .version(.init("1.5.29")!) }
        ))
        do {
            _ = try await relativeResolver.resolve()
            preconditionFailure("relative userExecutablePath must fail")
        } catch let error as GeminiTranslationClient.ClientError {
            guard case .configuredExecutableInvalid = error else {
                preconditionFailure("expected configuredExecutableInvalid, got \(error)")
            }
        }

        // 사용자 지정 경로가 깨졌을 때 lastExecutableInfo가 stale로 남지 않아야 한다.
        let fakeDir = tempDir.appendingPathComponent("not-a-binary-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeDir, withIntermediateDirectories: true)
        let dirClient = GeminiTranslationClient(configuration: .init(
            userExecutablePathProvider: { fakeDir.path }
        ))
        do {
            try await dirClient.connect(forceRefresh: true)
            preconditionFailure("directory path must be rejected")
        } catch let error as GeminiTranslationClient.ClientError {
            guard case .configuredExecutableInvalid = error else {
                preconditionFailure("directory must throw configuredExecutableInvalid, got \(error)")
            }
            let info = await dirClient.executableInfo
            precondition(info == nil, "failed resolution must clear executableInfo")
        }

        // 3) 실제 runVersionProbe: >64KB 출력에서 파이프 데드락 없이 종료, 취소 시 즉시 중단
        let noisyScript = tempDir.appendingPathComponent("noisy_agy.sh")
        try "#!/bin/sh\npython3 -c 'print(\"x\" * 100000)'\n".write(to: noisyScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: noisyScript.path)
        let noisyStart = ContinuousClock.now
        let noisyProbe = await GeminiTranslationClient.ExecutableResolver.runVersionProbe(
            executable: noisyScript,
            environment: ["PATH": "/usr/bin:/bin"],
            timeout: 5
        )
        precondition(noisyStart.duration(to: .now) < .seconds(3), "noisy output must not deadlock pipe")
        precondition(noisyProbe == .unparsable)

        let slowScript = tempDir.appendingPathComponent("slow_agy.sh")
        try "#!/bin/sh\nsleep 10\n".write(to: slowScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: slowScript.path)
        let cancelStart = ContinuousClock.now
        let probeTask = Task {
            await GeminiTranslationClient.ExecutableResolver.runVersionProbe(
                executable: slowScript,
                environment: ["PATH": "/usr/bin:/bin"],
                timeout: 10
            )
        }
        try await Task.sleep(for: .milliseconds(100))
        probeTask.cancel()
        _ = await probeTask.value
        precondition(cancelStart.duration(to: .now) < .seconds(2), "cancelled version probe must return immediately")

        // 사용자 지정 경로가 환경 변수보다 우선한다.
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

    private static func writeFakeAgyWrapper(at directory: URL, name: String, version: String, server: URL) throws -> URL {
        let wrapperURL = directory.appendingPathComponent(name)
        let script = """
        #!/bin/sh
        if [ "$1" = "--version" ]; then
          echo "\(version)"
          exit 0
        fi
        exec /usr/bin/python3 "\(server.path)" "$@"
        """
        try script.write(to: wrapperURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapperURL.path)
        return wrapperURL
    }

    private static func posixPermissions(at path: String) -> Int? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        return (attrs?[.posixPermissions] as? NSNumber)?.intValue
    }

    private static func testExecutableNilIsolationSweepAndCleanup(server: URL, tempDir: URL) async throws {
        let fm = FileManager.default
        let twoHoursAgo = Date().addingTimeInterval(-7200)
        let fakeAgy161 = try writeFakeAgyWrapper(at: tempDir, name: "fake-agy-161", version: "1.6.1", server: server)
        let fakeAgy162 = try writeFakeAgyWrapper(at: tempDir, name: "fake-agy-162", version: "1.6.2", server: server)

        // 1) 기존 홈: 양쪽 stale 정리, 보존 파일 유지, cliDirURL 0o700 생성·락 보유·disconnect 시 삭제, 1.6.1 경계
        let fakeHome = tempDir.appendingPathComponent("fake-home", isDirectory: true)
        let geminiRoot = fakeHome.appendingPathComponent(".gemini", isDirectory: true)
        let defaultAppDataDir = geminiRoot.appendingPathComponent("antigravity-cli", isDirectory: true)
        try fm.createDirectory(at: defaultAppDataDir, withIntermediateDirectories: true)

        let legacyStale = geminiRoot.appendingPathComponent("deepk-translation-\(UUID().uuidString)", isDirectory: true)
        let appDataStale = defaultAppDataDir.appendingPathComponent("deepk-translation-\(UUID().uuidString)", isDirectory: true)
        let conversationsDir = defaultAppDataDir.appendingPathComponent("conversations", isDirectory: true)
        let tokenFile = defaultAppDataDir.appendingPathComponent("antigravity-oauth-token")
        let settingsFile = defaultAppDataDir.appendingPathComponent("settings.json")
        try fm.createDirectory(at: legacyStale, withIntermediateDirectories: true)
        try fm.createDirectory(at: appDataStale, withIntermediateDirectories: true)
        try fm.createDirectory(at: conversationsDir, withIntermediateDirectories: true)
        try Data("stub".utf8).write(to: tokenFile)
        try Data("{}".utf8).write(to: settingsFile)
        for path in [legacyStale.path, appDataStale.path, conversationsDir.path, tokenFile.path, settingsFile.path] {
            try fm.setAttributes([.creationDate: twoHoursAgo, .modificationDate: twoHoursAgo], ofItemAtPath: path)
        }

        let logURL = tempDir.appendingPathComponent("exec-nil.jsonl")
        let client = GeminiTranslationClient(configuration: .init(
            environment: ["HOME": fakeHome.path, "FAKE_AGY_MODE": "ok", "FAKE_AGY_LOG": logURL.path],
            requestTimeout: 10,
            translationTimeout: 10,
            prewarmEnabled: false,
            userExecutablePathProvider: { fakeAgy161.path }
        ))
        try await client.connect(forceRefresh: true)
        let info161 = await client.executableInfo
        precondition(info161?.version == "1.6.1", "expected 1.6.1, got \(String(describing: info161))")
        precondition(info161?.isNewerThanTested == false, "1.6.1 must not be newer than testedCLIVersion")

        precondition(!fm.fileExists(atPath: legacyStale.path), "legacy stale dir under ~/.gemini must be swept")
        precondition(!fm.fileExists(atPath: appDataStale.path), "stale dir under ~/.gemini/antigravity-cli must be swept")
        precondition(fm.fileExists(atPath: conversationsDir.path), "conversations dir must be preserved")
        precondition(fm.fileExists(atPath: tokenFile.path), "antigravity-oauth-token must be preserved")
        precondition(fm.fileExists(atPath: settingsFile.path), "settings.json must be preserved")

        let events = try readLogEvents(at: logURL)
        guard let startup = events.first(where: { ($0["event"] as? String) == "startup" }),
              let argv = startup["argv"] as? [String],
              let idx = argv.firstIndex(of: "--cli_dir_name"),
              idx + 1 < argv.count
        else {
            preconditionFailure("missing --cli_dir_name in executableURL == nil startup")
        }
        let cliDirName = argv[idx + 1]
        let createdCLIDir = defaultAppDataDir.appendingPathComponent(cliDirName, isDirectory: true)
        precondition(fm.fileExists(atPath: createdCLIDir.path), "cliDirURL must be created under antigravity-cli")
        precondition(!fm.fileExists(atPath: geminiRoot.appendingPathComponent(cliDirName).path), "cliDirURL must not be created directly under ~/.gemini")
        precondition(posixPermissions(at: createdCLIDir.path) == 0o700, "cliDirURL must have 0o700 permissions")

        let lockPath = createdCLIDir.appendingPathComponent(GeminiTranslationClient.cliDirLockFileName).path
        let probeFD = Darwin.open(lockPath, O_RDWR | O_NOFOLLOW)
        precondition(probeFD >= 0, "active cliDirURL lock file must exist")
        let lockResult = flock(probeFD, LOCK_EX | LOCK_NB)
        let lockErrno = errno
        Darwin.close(probeFD)
        precondition(lockResult != 0 && lockErrno == EWOULDBLOCK, "active cliDirURL must hold exclusive flock")

        await client.disconnect()
        precondition(!fm.fileExists(atPath: createdCLIDir.path), "cliDirURL must be removed on disconnect")

        // 2) 신규 홈: ~/.gemini와 ~/.gemini/antigravity-cli 모두 0o700 생성, 1.6.2 -> isNewerThanTested == true
        let freshHome = tempDir.appendingPathComponent("fresh-home", isDirectory: true)
        try fm.createDirectory(at: freshHome, withIntermediateDirectories: true)
        let freshLogURL = tempDir.appendingPathComponent("fresh-home.jsonl")
        let freshClient = GeminiTranslationClient(configuration: .init(
            environment: ["HOME": freshHome.path, "FAKE_AGY_MODE": "ok", "FAKE_AGY_LOG": freshLogURL.path],
            requestTimeout: 10,
            translationTimeout: 10,
            prewarmEnabled: false,
            userExecutablePathProvider: { fakeAgy162.path }
        ))
        try await freshClient.connect(forceRefresh: true)
        let info162 = await freshClient.executableInfo
        precondition(info162?.version == "1.6.2", "expected 1.6.2, got \(String(describing: info162))")
        precondition(info162?.isNewerThanTested == true, "1.6.2 must be flagged newer than testedCLIVersion")

        let freshGemini = freshHome.appendingPathComponent(".gemini", isDirectory: true)
        let freshAppData = freshGemini.appendingPathComponent("antigravity-cli", isDirectory: true)
        precondition(posixPermissions(at: freshGemini.path) == 0o700, "newly created ~/.gemini must be 0o700")
        precondition(posixPermissions(at: freshAppData.path) == 0o700, "newly created ~/.gemini/antigravity-cli must be 0o700")
        await freshClient.disconnect()
        precondition(fm.fileExists(atPath: freshAppData.path), "disconnect must keep ~/.gemini/antigravity-cli")

        // 3) executableURL != nil 경로에서도 래퍼(실제 agy)가 만든 --cli_dir_name 디렉터리는 disconnect 시 정리된다.
        let fixedHome = tempDir.appendingPathComponent("fixed-home", isDirectory: true)
        let fixedAppData = fixedHome.appendingPathComponent(".gemini/antigravity-cli", isDirectory: true)
        try fm.createDirectory(at: fixedAppData, withIntermediateDirectories: true)
        let creatingWrapper = tempDir.appendingPathComponent("creating-agy-wrapper")
        let creatingScript = """
        #!/bin/sh
        prev=""
        for arg in "$@"; do
          if [ "$prev" = "--cli_dir_name" ]; then
            mkdir -p "$HOME/.gemini/antigravity-cli/$arg"
          fi
          prev="$arg"
        done
        exec /usr/bin/python3 "\(server.path)" "$@"
        """
        try creatingScript.write(to: creatingWrapper, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: creatingWrapper.path)
        let fixedLogURL = tempDir.appendingPathComponent("fixed-exec.jsonl")
        let fixedClient = GeminiTranslationClient(configuration: .init(
            executableURL: creatingWrapper,
            environment: ["HOME": fixedHome.path, "FAKE_AGY_MODE": "ok", "FAKE_AGY_LOG": fixedLogURL.path],
            requestTimeout: 10,
            translationTimeout: 10,
            prewarmEnabled: false
        ))
        try await fixedClient.connect(forceRefresh: true)
        let fixedEvents = try readLogEvents(at: fixedLogURL)
        guard let fixedStartup = fixedEvents.first(where: { ($0["event"] as? String) == "startup" }),
              let fixedArgv = fixedStartup["argv"] as? [String],
              let fixedIdx = fixedArgv.firstIndex(of: "--cli_dir_name"),
              fixedIdx + 1 < fixedArgv.count
        else {
            preconditionFailure("missing --cli_dir_name in executableURL != nil startup")
        }
        let fixedCLIDir = fixedAppData.appendingPathComponent(fixedArgv[fixedIdx + 1], isDirectory: true)
        precondition(fm.fileExists(atPath: fixedCLIDir.path), "wrapper must have created cliDirURL")
        await fixedClient.disconnect()
        precondition(!fm.fileExists(atPath: fixedCLIDir.path), "disconnect must remove cliDirURL even when executableURL != nil")
    }

    private static func testStaleCLIDirectorySweep(tempDir: URL) throws {
        // HOME 빈 문자열/상대 경로 방어 검증
        let fallbackHome = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent(".gemini", isDirectory: true)
        precondition(GeminiTranslationClient.resolveGeminiRoot(environment: ["HOME": ""]) == fallbackHome)
        precondition(GeminiTranslationClient.resolveGeminiRoot(environment: ["HOME": "relative/home"]) == fallbackHome)
        let explicitHome = GeminiTranslationClient.resolveGeminiRoot(environment: ["HOME": tempDir.path])
        precondition(explicitHome == tempDir.appendingPathComponent(".gemini", isDirectory: true))

        let dir = tempDir.appendingPathComponent("sweep-root", isDirectory: true)
        let staleDir = dir.appendingPathComponent("deepk-translation-\(UUID().uuidString)", isDirectory: true)
        let withinHourDir = dir.appendingPathComponent("deepk-translation-\(UUID().uuidString)", isDirectory: true)
        let prefixMismatchDir = dir.appendingPathComponent("backup-deepk-translation-\(UUID().uuidString)", isDirectory: true)
        let barePrefixDir = dir.appendingPathComponent("deepk-translation", isDirectory: true)
        let nonUUIDDir = dir.appendingPathComponent("deepk-translation-not-a-uuid", isDirectory: true)
        let regularFile = dir.appendingPathComponent("deepk-translation-\(UUID().uuidString)")
        let symlinkTarget = dir.appendingPathComponent("symlink-target", isDirectory: true)
        let symlinkEntry = dir.appendingPathComponent("deepk-translation-\(UUID().uuidString)")
        let lockedActiveDir = dir.appendingPathComponent("deepk-translation-\(UUID().uuidString)", isDirectory: true)
        let conversationsDir = dir.appendingPathComponent("conversations", isDirectory: true)
        let tokenFile = dir.appendingPathComponent("antigravity-oauth-token")
        let settingsFile = dir.appendingPathComponent("settings.json")

        let fm = FileManager.default
        for d in [staleDir, withinHourDir, prefixMismatchDir, barePrefixDir, nonUUIDDir, symlinkTarget, lockedActiveDir, conversationsDir] {
            try fm.createDirectory(at: d, withIntermediateDirectories: true)
        }
        try Data("keep".utf8).write(to: regularFile)
        try Data("target".utf8).write(to: symlinkTarget.appendingPathComponent("keep.txt"))
        try fm.createSymbolicLink(at: symlinkEntry, withDestinationURL: symlinkTarget)
        try Data("stub".utf8).write(to: tokenFile)
        try Data("{}".utf8).write(to: settingsFile)

        let activeLockPath = lockedActiveDir.appendingPathComponent(GeminiTranslationClient.cliDirLockFileName).path
        let activeFD = Darwin.open(activeLockPath, O_CREAT | O_RDWR | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        precondition(activeFD >= 0)
        precondition(flock(activeFD, LOCK_EX | LOCK_NB) == 0)
        defer { Darwin.close(activeFD) }

        let twoHoursAgo = Date().addingTimeInterval(-7200)
        let thirtyMinutesAgo = Date().addingTimeInterval(-1800)
        for path in [staleDir.path, prefixMismatchDir.path, barePrefixDir.path, nonUUIDDir.path, regularFile.path, lockedActiveDir.path, conversationsDir.path, tokenFile.path, settingsFile.path] {
            try fm.setAttributes([.creationDate: twoHoursAgo, .modificationDate: twoHoursAgo], ofItemAtPath: path)
        }
        try fm.setAttributes([.creationDate: thirtyMinutesAgo, .modificationDate: thirtyMinutesAgo], ofItemAtPath: withinHourDir.path)

        // 심볼릭 링크 자체의 mtime도 2시간 전으로 설정한다.
        var times = [
            timeval(tv_sec: Int(twoHoursAgo.timeIntervalSince1970), tv_usec: 0),
            timeval(tv_sec: Int(twoHoursAgo.timeIntervalSince1970), tv_usec: 0)
        ]
        _ = symlinkEntry.path.withCString { lutimes($0, &times) }

        GeminiTranslationClient.sweepStaleCLIDirectories(in: dir)

        precondition(!fm.fileExists(atPath: staleDir.path), "stale deepk-translation-<UUID> directory must be removed")
        precondition(fm.fileExists(atPath: withinHourDir.path), "30-minute-old directory must be kept within 1h cutoff")
        precondition(fm.fileExists(atPath: prefixMismatchDir.path), "prefix mismatch directory must be kept")
        precondition(fm.fileExists(atPath: barePrefixDir.path), "bare prefix directory must be kept")
        precondition(fm.fileExists(atPath: nonUUIDDir.path), "non-UUID directory must be kept")
        precondition(fm.fileExists(atPath: regularFile.path), "regular file must be kept")
        precondition((try? fm.destinationOfSymbolicLink(atPath: symlinkEntry.path)) != nil, "symlink must be kept")
        precondition(fm.fileExists(atPath: symlinkTarget.appendingPathComponent("keep.txt").path), "symlink target must be kept")
        precondition(fm.fileExists(atPath: lockedActiveDir.path), "actively locked directory must be kept")
        precondition(fm.fileExists(atPath: conversationsDir.path), "conversations directory must be kept")
        precondition(fm.fileExists(atPath: tokenFile.path), "antigravity-oauth-token must be kept")
        precondition(fm.fileExists(atPath: settingsFile.path), "settings.json must be kept")
    }
}
