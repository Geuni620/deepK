import AppKit
import Observation

@MainActor
@Observable
/// 창 표시 정책은 번역 상태와 분리하고 실제 리사이즈는 AppModel의 위임을 통해 받는다.
final class WindowPresentation {
    enum Preset: String, CaseIterable, Identifiable {
        case last
        case small
        case large

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .last: "마지막 크기"
            case .small: "항상 작게"
            case .large: "항상 크게"
            }
        }
    }

    typealias OpeningPreference = Preset

    enum SizeMode: Equatable {
        case small
        case large
        case custom

        var displayName: String {
            switch self {
            case .small: "작게"
            case .large: "크게"
            case .custom: "사용자 크기"
            }
        }
    }

    static let smallSize = CGSize(width: 420, height: 296)
    static let largeSize = CGSize(width: 880, height: 600)
    static let expandedWidthThreshold: CGFloat = 720

    static let presetDefaultsKey = "deepK.windowPresentation.openPreset"
    static let lastSizeDefaultsKey = "deepK.windowPresentation.lastSize"

    var openPreset: Preset {
        didSet {
            defaults.set(openPreset.rawValue, forKey: Self.presetDefaultsKey)
        }
    }

    var openingPreference: OpeningPreference {
        get { openPreset }
        set { setOpeningPreference(newValue) }
    }

    private(set) var lastSize: CGSize

    private(set) var currentFrame: NSRect?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let reduceMotion: () -> Bool
    @ObservationIgnored private weak var window: NSWindow?

    init(
        defaults: UserDefaults = .standard,
        reduceMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    ) {
        self.defaults = defaults
        self.reduceMotion = reduceMotion
        self.openPreset = Self.loadPreset(from: defaults)
        self.lastSize = Self.loadSize(from: defaults) ?? Self.smallSize
    }

    convenience init(
        userDefaults: UserDefaults,
        reduceMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    ) {
        self.init(defaults: userDefaults, reduceMotion: reduceMotion)
    }

    var smallWindowSize: CGSize { Self.smallSize }
    var largeWindowSize: CGSize { Self.largeSize }

    var openingSize: CGSize {
        switch openPreset {
        case .last: lastSize
        case .small: Self.smallSize
        case .large: Self.largeSize
        }
    }

    var currentSize: CGSize {
        currentFrame?.size ?? window?.frame.size ?? Self.smallSize
    }

    var sizeMode: SizeMode { Self.sizeMode(for: currentSize) }
    var displayName: String { sizeMode.displayName }
    var currentSizeLabel: String { displayName }
    var isExpanded: Bool { Self.isExpanded(width: currentSize.width) }

    func attach(_ window: NSWindow) {
        self.window = window
        currentFrame = window.frame
    }

    @discardableResult
    func applyOnOpen() -> CGSize {
        let size = openingSize
        guard let window else { return size }
        resize(window, to: size)
        return size
    }

    @discardableResult
    func preview() -> CGSize {
        currentFrame?.size ?? window?.frame.size ?? Self.smallSize
    }

    @discardableResult
    func toggleSize() -> CGSize {
        let next = isExpanded ? Self.smallSize : Self.largeSize
        if let window {
            resize(window, to: next)
        } else {
            recordSize(next, frame: frame(for: next, basedOn: currentFrame))
        }
        return next
    }

    func setCurrentSize(_ mode: SizeMode) {
        guard mode != .custom else { return }
        let next = mode == .small ? Self.smallSize : Self.largeSize
        if let window { resize(window, to: next) }
        else { recordSize(next, frame: frame(for: next, basedOn: currentFrame)) }
    }

    func setPreset(_ preset: Preset) {
        openPreset = preset
    }

    func setOpeningPreference(_ preference: OpeningPreference) {
        setPreset(preference)
    }

    func didResize(_ window: NSWindow) {
        guard self.window === window else {
            return
        }
        let visibleFrame = window.screen?.visibleFrame
        didResize(window.frame, visibleFrame: visibleFrame, applyingTo: window)
    }

    func didResize(_ frame: NSRect) {
        didResize(frame, visibleFrame: nil, applyingTo: nil)
    }

    func didResize(_ frame: NSRect, within visibleFrame: NSRect) {
        didResize(frame, visibleFrame: visibleFrame, applyingTo: nil)
    }

    static func isExpanded(width: CGFloat) -> Bool {
        width >= expandedWidthThreshold
    }

    static func sizeMode(for size: CGSize) -> SizeMode {
        if approximatelyEqual(size, Self.smallSize) { return .small }
        if approximatelyEqual(size, Self.largeSize) { return .large }
        return .custom
    }

    // AppKit 좌표의 아래쪽 원점 대신 창 왼쪽 위를 기준으로 화면 안에 맞춘다.
    static func clampedFrame(_ frame: NSRect, within visibleFrame: NSRect) -> NSRect {
        guard frame.width.isFinite, frame.height.isFinite,
              visibleFrame.width.isFinite, visibleFrame.height.isFinite,
              visibleFrame.width > 0, visibleFrame.height > 0 else {
            return frame
        }

        let width = min(max(frame.width, 0), visibleFrame.width)
        let height = min(max(frame.height, 0), visibleFrame.height)

        let x = min(max(frame.minX, visibleFrame.minX), visibleFrame.maxX - width)
        let top = min(max(frame.maxY, visibleFrame.minY + height), visibleFrame.maxY)
        let y = top - height
        return NSRect(x: x, y: y, width: width, height: height)
    }

    private func didResize(
        _ frame: NSRect,
        visibleFrame: NSRect?,
        applyingTo window: NSWindow?
    ) {
        let clamped = visibleFrame.map { Self.clampedFrame(frame, within: $0) } ?? frame
        if let window, clamped != frame {
            window.setFrame(clamped, display: true)
        }
        guard clamped.width > 0, clamped.height > 0,
              clamped.width.isFinite, clamped.height.isFinite else { return }
        recordSize(clamped.size, frame: clamped)
    }

    private func resize(_ window: NSWindow, to size: CGSize) {
        guard size.width > 0, size.height > 0,
              size.width.isFinite, size.height.isFinite else { return }
        let proposed = frame(for: size, basedOn: window.frame)
        let visibleFrame = window.screen?.visibleFrame
            ?? NSScreen.main?.visibleFrame
        let target = visibleFrame.map { Self.clampedFrame(proposed, within: $0) } ?? proposed
        window.setFrame(target, display: true, animate: window.isVisible && !reduceMotion())
        recordSize(target.size, frame: target)
    }

    private func frame(for size: CGSize, basedOn frame: NSRect?) -> NSRect {
        let base = frame ?? NSRect(origin: .zero, size: currentSize)
        return NSRect(x: base.minX, y: base.maxY - size.height,
                      width: size.width, height: size.height)
    }

    private func recordSize(_ size: CGSize, frame: NSRect?) {
        guard size.width > 0, size.height > 0,
              size.width.isFinite, size.height.isFinite else { return }
        lastSize = size
        defaults.set([Double(size.width), Double(size.height)], forKey: Self.lastSizeDefaultsKey)
        currentFrame = frame ?? NSRect(origin: .zero, size: size)
    }

    private static func loadPreset(from defaults: UserDefaults) -> Preset {
        guard let raw = defaults.string(forKey: Self.presetDefaultsKey),
              let preset = Preset(rawValue: raw) else { return .last }
        return preset
    }

    private static func loadSize(from defaults: UserDefaults) -> CGSize? {
        guard let values = defaults.array(forKey: Self.lastSizeDefaultsKey),
              values.count == 2,
              let width = (values[0] as? NSNumber)?.doubleValue,
              let height = (values[1] as? NSNumber)?.doubleValue,
              width.isFinite, height.isFinite, width > 0, height > 0 else {
            return nil
        }
        return CGSize(width: max(width, Self.smallSize.width), height: max(height, Self.smallSize.height))
    }

    private static func approximatelyEqual(_ lhs: CGSize, _ rhs: CGSize) -> Bool {
        abs(lhs.width - rhs.width) <= 0.5 && abs(lhs.height - rhs.height) <= 0.5
    }
}


// An ordinary window activates on click and participates in normal window ordering.
// Unlike an auxiliary panel, it remains visible when another app becomes active.
final class TranslationPanel: NSWindow {
    override init(contentRect: NSRect, styleMask style: NSWindow.StyleMask, backing: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: style, backing: backing, defer: flag)
        collectionBehavior = [.moveToActiveSpace, .fullScreenNone]
        level = .normal
        hidesOnDeactivate = false
    }

    override func animationResizeTime(_ newFrame: NSRect) -> TimeInterval { 0.25 }
}

/// 다른 앱이 전체 화면(영상 전체 화면 포함)으로 화면을 덮고 있는지 판단한다.
/// 그 위에 번역 창을 올리면 보던 영상을 가리므로, 백그라운드 호출은 전체 화면이 끝난 뒤 창을 보여 준다.
enum FullScreenCover {
    struct WindowInfo: Equatable {
        /// CGWindowList 좌표: 주 화면 왼쪽 위가 원점이다.
        var bounds: CGRect
        var layer: Int
        var ownerPID: pid_t
    }

    /// 맨 앞 앱의 포커스 창. `frame`은 CGWindowList와 같은 좌표(주 화면 왼쪽 위 원점)이다.
    struct FocusedWindow: Equatable {
        var fullScreen: Bool
        var frame: CGRect?
    }

    /// AppKit 좌표(주 화면 왼쪽 아래 원점)의 화면 영역을 CGWindowList 좌표로 바꾼다. `primaryHeight`는 주 화면 높이다.
    static func windowListRect(screenFrame: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: screenFrame.minX, y: primaryHeight - screenFrame.maxY, width: screenFrame.width, height: screenFrame.height)
    }

    static func covers(screenFrame: CGRect, primaryHeight: CGFloat, windows: [WindowInfo], excluding pid: pid_t) -> Bool {
        let target = windowListRect(screenFrame: screenFrame, primaryHeight: primaryHeight)
        return windows.contains { window in
            window.layer == 0 && window.ownerPID != pid
                && abs(window.bounds.minX - target.minX) <= 1 && abs(window.bounds.minY - target.minY) <= 1
                && abs(window.bounds.width - target.width) <= 1 && abs(window.bounds.height - target.height) <= 1
        }
    }

    /// 맨 앞 앱의 포커스 창은 자기가 있는 화면에 대해서만 답한다. 다른 화면이면 nil을 돌려 창 목록으로 판단하게 한다.
    static func focusedWindowAnswer(_ focused: FocusedWindow, screenFrame: CGRect, primaryHeight: CGFloat) -> Bool? {
        guard let frame = focused.frame else { return focused.fullScreen }
        let target = windowListRect(screenFrame: screenFrame, primaryHeight: primaryHeight)
        return target.contains(CGPoint(x: frame.midX, y: frame.midY)) ? focused.fullScreen : nil
    }

    /// 창이 뜰 화면이 전체 화면으로 덮여 있으면 true. 손쉬운 사용 권한이 있고 맨 앞 앱의 창이 그 화면에 있으면
    /// macOS가 알려 주는 전체 화면 상태를 쓰고, 그 밖에는 화면 전체를 덮는 다른 앱의 창이 있는지로 판단한다.
    @MainActor static func isActive(on screen: NSScreen?) -> Bool {
        if AXIsProcessTrusted(), let screen, let primary = NSScreen.screens.first,
           let frontmost = NSWorkspace.shared.frontmostApplication,
           frontmost.processIdentifier != ProcessInfo.processInfo.processIdentifier,
           let focused = focusedWindow(frontmost.processIdentifier),
           let answer = focusedWindowAnswer(focused, screenFrame: screen.frame, primaryHeight: primary.frame.height) {
            return answer
        }
        return windowCovers(screen)
    }

    private static func focusedWindow(_ pid: pid_t) -> FocusedWindow? {
        let application = AXUIElementCreateApplication(pid)
        // 응답하지 않는 앱 때문에 메인 스레드가 오래 멈추지 않게 한다. 시간 제한은 요소마다 따로 건다.
        AXUIElementSetMessagingTimeout(application, 0.25)
        guard let value = attribute(application, kAXFocusedWindowAttribute),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let window = value as! AXUIElement
        AXUIElementSetMessagingTimeout(window, 0.25)
        guard let fullScreen = attribute(window, "AXFullScreen") as? Bool else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        guard let position = attribute(window, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              let extent = attribute(window, kAXSizeAttribute), CFGetTypeID(extent) == AXValueGetTypeID(),
              AXValueGetValue(extent as! AXValue, .cgSize, &size) else {
            return FocusedWindow(fullScreen: fullScreen, frame: nil)
        }
        return FocusedWindow(fullScreen: fullScreen, frame: CGRect(origin: origin, size: size))
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    @MainActor private static func windowCovers(_ screen: NSScreen?) -> Bool {
        guard let screen, let primary = NSScreen.screens.first,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return false }
        let windows = list.compactMap { info -> WindowInfo? in
            guard let layer = info[kCGWindowLayer as String] as? Int,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return nil }
            return WindowInfo(bounds: rect, layer: layer, ownerPID: pid)
        }
        return covers(screenFrame: screen.frame, primaryHeight: primary.frame.height,
                      windows: windows, excluding: ProcessInfo.processInfo.processIdentifier)
    }
}
