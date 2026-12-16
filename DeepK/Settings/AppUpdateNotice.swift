import AppKit
import SwiftUI

/// Esc reaches the panel only when no SwiftUI button claims it (Cancel and Close do while installing or failed).
private final class AppUpdatePanel: NSPanel {
    var onEscape: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { onEscape?() }
}

/// A nonactivating update notice does not take focus from the text being read.
@MainActor
final class AppUpdateNotice: NSObject, NSWindowDelegate {
    /// The notice has a fixed width; its height always comes from the content.
    static let contentWidth: CGFloat = 360

    /// Only Skip declines a version for good. Closing (X, ⌘W, Esc) hides it for this run, so a version is never
    /// lost to a stray close or a close after cancelling a download.
    enum Dismissal: Equatable { case skip, closeForNow }

    static func apply(_ dismissal: Dismissal, release: AppRelease, updates: AppUpdateController) {
        if dismissal == .skip { updates.skip(release) }
    }

    /// Right after launch the status item can report a frame outside the menu bar, which put the notice in a
    /// screen's lower corner. Follow the anchor only while it sits in a screen's top band.
    nonisolated static func menuBarAnchor(_ anchor: CGRect?, screenFrames: [CGRect]) -> CGRect? {
        guard let frame = anchor, !frame.isEmpty,
              let screen = screenFrames.first(where: { $0.intersects(frame) }),
              frame.minY >= screen.maxY - 64 else { return nil }
        return frame
    }

    private var panel: NSPanel?
    private weak var updates: AppUpdateController?
    private var anchorFrame: CGRect?

    var isVisible: Bool { panel?.isVisible == true }

    @discardableResult
    func present(_ release: AppRelease, currentVersion: AppVersion, updates: AppUpdateController, near anchor: CGRect?) -> Bool {
        if let existing = panel, existing.isVisible, updates.isInstalling {
            NSApp.unhideWithoutActivation()
            existing.orderFrontRegardless()
            return true
        }
        dismiss()
        updates.resetInstallError()
        self.updates = updates
        self.anchorFrame = anchor

        let panel = AppUpdatePanel(contentRect: NSRect(x: 0, y: 0, width: Self.contentWidth, height: 140),
                            styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        // The title stays for VoiceOver and Mission Control; the heading inside says the same thing.
        panel.title = DKLocalized("deepK 업데이트")
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.appearance = NSAppearance(named: .aqua)
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.delegate = self
        panel.onEscape = { [weak self] in
            guard updates.installState == .idle else { return }
            self?.dismiss()
        }

        let hostingView = NSHostingView(rootView: AppUpdateNoticeView(
            release: release,
            currentVersion: currentVersion,
            updates: updates,
            onSkip: { [weak self] in
                Self.apply(.skip, release: release, updates: updates)
                self?.dismiss()
            },
            onClose: { [weak self] in
                Self.apply(.closeForNow, release: release, updates: updates)
                self?.dismiss()
            },
            onUpdateNow: { updates.installAvailableUpdate() },
            onCancel: { updates.cancelInstall() },
            onOpenReleasePage: {
                NSWorkspace.shared.open(release.pageURL)
            },
            onLayoutChange: { [weak self] in self?.resizeToFit() }
        ))
        hostingView.sizingOptions = [.intrinsicContentSize]
        panel.contentView = hostingView
        let size = hostingView.fittingSize
        panel.setContentSize(size)
        panel.contentMinSize = NSSize(width: Self.contentWidth, height: 100)
        panel.contentMaxSize = NSSize(width: Self.contentWidth, height: 420)

        position(panel, near: anchor)
        self.panel = panel
        NSApp.unhideWithoutActivation()
        panel.orderFrontRegardless()
        return true
    }

    func bringToFront() {
        guard let panel, panel.isVisible else { return }
        NSApp.unhideWithoutActivation()
        panel.orderFrontRegardless()
    }

    nonisolated static func allowsWindowClose(for state: AppUpdateInstallState) -> Bool {
        switch state {
        case .verifying, .installing:
            return false
        case .idle, .checking, .downloading, .relaunching, .failed:
            return true
        }
    }

    /// `@MainActor` Task(`dispatch_main_queue`) 실행 프레임 안에서 `NSApp.terminate(nil)`을 바로 호출하면
    /// `applicationShouldTerminate`가 `.terminateLater`를 반환했을 때 중첩 모달 런루프가 `dispatch_main_queue`를 막아
    /// 종료 정리 Task와 타임아웃이 교착된다. 메인 `RunLoop`의 `.default` 모드로 넘겨 직렬 큐 프레임 및
    /// 메뉴 추적(`.eventTracking`)·모달 세션(`.modalPanel`) 밖에서 종료를 시작한다.
    static func requestDeferredTermination(on application: NSApplication = NSApp) {
        if application.modalWindow != nil {
            application.abortModal()
        }
        RunLoop.main.perform(inModes: [.default]) {
            MainActor.assumeIsolated {
                application.terminate(nil)
            }
        }
    }

    /// `NSApp.terminate(.terminateLater)`의 중첩 모달 런루프에서 `dispatch_main_queue`가 막혀도
    /// 안전 타임아웃이 반드시 실행되도록 `RunLoop.main`의 `.common`·`.modalPanel` 모드에 타이머를 등록한다.
    static func scheduleTerminationFailsafe(
        timeout: TimeInterval = 2,
        onFire: @escaping @MainActor @Sendable () -> Void
    ) -> Timer {
        let timer = Timer(timeInterval: timeout, repeats: false) { _ in
            MainActor.assumeIsolated {
                onFire()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .modalPanel)
        return timer
    }

    func dismiss() {
        if updates?.installState.canCancel == true {
            updates?.cancelInstall()
        }
        panel?.delegate = nil
        panel?.orderOut(nil)
        panel = nil
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Only block manual dismissal mid-verification/swap; relaunching must remain closable.
        guard let state = updates?.installState else { return true }
        return Self.allowsWindowClose(for: state)
    }

    func windowWillClose(_ notification: Notification) {
        if updates?.installState.canCancel == true {
            updates?.cancelInstall()
        }
        panel = nil
    }

    private func position(_ panel: NSPanel, near anchor: CGRect?) {
        let validAnchor = Self.menuBarAnchor(anchor, screenFrames: NSScreen.screens.map(\.frame))
        if let screen = validAnchor.flatMap({ frame in NSScreen.screens.first { $0.frame.intersects(frame) } }) ?? NSScreen.main {
            let bounds = screen.visibleFrame
            let desiredX = (validAnchor?.maxX ?? bounds.maxX) - panel.frame.width
            let x = min(max(desiredX, bounds.minX + 12), max(bounds.minX + 12, bounds.maxX - panel.frame.width - 12))
            panel.setFrameTopLeftPoint(NSPoint(x: x, y: min(validAnchor?.minY ?? bounds.maxY, bounds.maxY) - 8))
        } else {
            panel.center()
        }
    }

    private func resizeToFit() {
        guard let panel, let contentView = panel.contentView else { return }
        contentView.layoutSubtreeIfNeeded()
        let fitting = contentView.fittingSize
        let currentFrame = panel.frame
        let newContentHeight = max(fitting.height, 100)
        let newFrameSize = panel.frameRect(forContentRect: NSRect(x: 0, y: 0, width: Self.contentWidth, height: newContentHeight)).size
        guard abs(newFrameSize.height - currentFrame.height) > 1 else { return }
        let topY = currentFrame.maxY
        let updatedFrame = NSRect(x: currentFrame.origin.x, y: topY - newFrameSize.height, width: newFrameSize.width, height: newFrameSize.height)
        panel.setFrame(updatedFrame, display: true)
    }
}

private struct AppUpdateNoticeView: View {
    let release: AppRelease
    let currentVersion: AppVersion
    let updates: AppUpdateController
    let onSkip: () -> Void
    let onClose: () -> Void
    let onUpdateNow: () -> Void
    let onCancel: () -> Void
    let onOpenReleasePage: () -> Void
    let onLayoutChange: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 44, height: 44)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(headingText)
                        .font(.system(size: 13, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    versionChange
                    detailContent
                }
            }
            footerRow
        }
        // Top inset clears the transparent title bar's close button.
        .padding(EdgeInsets(top: 30, leading: 18, bottom: 16, trailing: 18))
        .frame(width: AppUpdateNotice.contentWidth, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .ignoresSafeArea()
        .onChange(of: updates.installState) { _, _ in
            onLayoutChange()
        }
    }

    private var headingText: String {
        switch updates.installState {
        case .idle:
            DKLocalized("새 버전이 있습니다")
        case .checking, .downloading, .verifying, .installing:
            DKLocalized("deepK 업데이트 중…")
        case .relaunching:
            DKLocalized("새 버전으로 다시 여는 중…")
        case .failed:
            DKLocalized("업데이트하지 못했습니다")
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        switch updates.installState {
        case .idle:
            Text(DKLocalized("지금 업데이트하면 새 버전을 자동으로 내려받아 설치하고 다시 엽니다. 건너뛰면 이 버전은 다시 알리지 않으며, 메뉴 막대에서 언제든 업데이트할 수 있습니다."))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .checking:
            progressSection(progress: nil, caption: DKLocalized("업데이트 정보를 확인하는 중…"))
        case .downloading(let progress):
            progressSection(progress: progress, caption: downloadCaption(progress: progress))
        case .verifying:
            progressSection(progress: nil, caption: DKLocalized("파일 무결성과 서명을 확인하는 중…"))
        case .installing:
            progressSection(progress: nil, caption: DKLocalized("앱을 교체하는 중…"))
        case .relaunching:
            progressSection(progress: 1, caption: DKLocalized("잠시 후 새 버전이 열립니다."))
        case .failed(let message):
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func progressSection(progress: Double?, caption: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if let progress {
                ProgressView(value: progress, total: 1)
                    .progressViewStyle(.linear)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
            }
            Text(caption)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 2)
    }

    private func downloadCaption(progress: Double?) -> String {
        guard let progress else { return DKLocalized("새 버전을 내려받는 중…") }
        let percent = Int((min(max(progress, 0), 1) * 100).rounded())
        return DKFormat("새 버전을 내려받는 중… (%1$@)", "\(percent)%")
    }

    @ViewBuilder
    private var footerRow: some View {
        switch updates.installState {
        case .idle:
            HStack(spacing: 8) {
                Button(DKLocalized("릴리스 노트"), action: onOpenReleasePage)
                    .font(.system(size: 11))
                    .buttonStyle(.link)
                Spacer(minLength: 0)
                Button(DKLocalized("건너뛰기"), action: onSkip)
                Button(DKLocalized("지금 업데이트"), action: onUpdateNow)
                    .buttonStyle(.borderedProminent)
            }
            .controlSize(.regular)
        case .checking, .downloading, .verifying, .installing, .relaunching:
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                if updates.installState.canCancel {
                    Button(DKLocalized("취소"), action: onCancel)
                        .keyboardShortcut(.cancelAction)
                }
            }
            .controlSize(.regular)
        case .failed:
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    Button(DKLocalized("릴리스 페이지 열기"), action: onOpenReleasePage)
                        .font(.system(size: 11))
                        .buttonStyle(.link)
                    Spacer(minLength: 0)
                    Button(DKLocalized("닫기"), action: onClose)
                        .keyboardShortcut(.cancelAction)
                    Button(DKLocalized("다시 시도"), action: onUpdateNow)
                        .buttonStyle(.borderedProminent)
                }
                VStack(alignment: .trailing, spacing: 8) {
                    HStack(spacing: 8) {
                        Button(DKLocalized("닫기"), action: onClose)
                            .keyboardShortcut(.cancelAction)
                        Button(DKLocalized("다시 시도"), action: onUpdateNow)
                            .buttonStyle(.borderedProminent)
                    }
                    Button(DKLocalized("릴리스 페이지 열기"), action: onOpenReleasePage)
                        .font(.system(size: 11))
                        .buttonStyle(.link)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .controlSize(.regular)
        }
    }

    /// Numbers only, so the row needs no translation; the localized sentence is read aloud instead.
    private var versionChange: some View {
        HStack(spacing: 6) {
            Text(currentVersion.description)
                .foregroundStyle(.secondary)
            Image(systemName: "arrow.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
            Text(release.version.description)
                .fontWeight(.semibold)
        }
        .font(.system(size: 12).monospacedDigit())
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Color.primary.opacity(0.06), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(DKFormat("deepK %1$@ 사용 가능 · 현재 %2$@", release.version, currentVersion))
    }
}
