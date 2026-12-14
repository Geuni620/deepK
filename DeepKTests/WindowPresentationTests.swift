import AppKit
import Foundation

@main
struct WindowPresentationTests {
    @MainActor static func main() {
        _ = NSApplication.shared
        let window = TranslationPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 296),
            styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: true)
        precondition(window.level == .normal && !window.hidesOnDeactivate,
                     "translation uses normal ordering and remains visible when inactive")
        precondition(window.canBecomeKey && !window.styleMask.contains(.nonactivatingPanel),
                     "clicking translation must allow keyboard focus and app activation")
        precondition(window.collectionBehavior == [.moveToActiveSpace, .fullScreenNone],
                     "translation belongs to one Space and must not accompany full-screen windows")
        testOpeningResizeDoesNotAnimate()
        testFullScreenCoverDetection()
        testDefaultPolicyAndPersistence()
        testManualResizeAndPreviewPolicy()
        testToggleAndLayoutThreshold()
        testClampingRetainsTopLeft()
        print("Window presentation policy and geometry checks passed")
    }

    private final class ResizeRecordingWindow: NSWindow {
        var resizeAnimationFlags: [Bool] = []

        override func setFrame(_ frameRect: NSRect, display flag: Bool, animate animateFlag: Bool) {
            resizeAnimationFlags.append(animateFlag)
            super.setFrame(frameRect, display: flag, animate: animateFlag)
        }
    }

    private static func testFullScreenCoverDetection() {
        typealias Info = FullScreenCover.WindowInfo
        let own: pid_t = 100, other: pid_t = 200
        // 주 화면 1440×900, 오른쪽 보조 화면 1920×1080(아래쪽 정렬). AppKit 좌표는 왼쪽 아래 원점이다.
        let primary = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let secondary = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        let primaryFull = Info(bounds: CGRect(x: 0, y: 0, width: 1440, height: 900), layer: 0, ownerPID: other)
        precondition(FullScreenCover.covers(screenFrame: primary, primaryHeight: 900, windows: [primaryFull], excluding: own),
                     "another app's window filling the screen is full screen")
        let zoomed = Info(bounds: CGRect(x: 0, y: 25, width: 1440, height: 800), layer: 0, ownerPID: other)
        precondition(!FullScreenCover.covers(screenFrame: primary, primaryHeight: 900, windows: [zoomed], excluding: own),
                     "a maximized window below the menu bar is not full screen")
        let menuBar = Info(bounds: CGRect(x: 0, y: 0, width: 1440, height: 900), layer: 25, ownerPID: other)
        precondition(!FullScreenCover.covers(screenFrame: primary, primaryHeight: 900, windows: [menuBar], excluding: own),
                     "system overlays above normal windows do not count")
        let ownFull = Info(bounds: CGRect(x: 0, y: 0, width: 1440, height: 900), layer: 0, ownerPID: own)
        precondition(!FullScreenCover.covers(screenFrame: primary, primaryHeight: 900, windows: [ownFull], excluding: own),
                     "deepK's own windows never block deepK")
        // 보조 화면은 CGWindowList 좌표에서 y = 900 - 1080 = -180에서 시작한다.
        let secondaryFull = Info(bounds: CGRect(x: 1440, y: -180, width: 1920, height: 1080), layer: 0, ownerPID: other)
        precondition(FullScreenCover.covers(screenFrame: secondary, primaryHeight: 900, windows: [secondaryFull], excluding: own),
                     "full screen on a secondary display is found in flipped coordinates")
        precondition(!FullScreenCover.covers(screenFrame: primary, primaryHeight: 900, windows: [secondaryFull], excluding: own),
                     "full screen on another display leaves this display free")
        let offset = Info(bounds: CGRect(x: 0, y: 25, width: 1440, height: 900), layer: 0, ownerPID: other)
        precondition(!FullScreenCover.covers(screenFrame: primary, primaryHeight: 900, windows: [offset], excluding: own),
                     "a screen-sized window pushed below the top is not full screen")
        let short = Info(bounds: CGRect(x: 0, y: 0, width: 1440, height: 875), layer: 0, ownerPID: other)
        precondition(!FullScreenCover.covers(screenFrame: primary, primaryHeight: 900, windows: [short], excluding: own),
                     "a window shorter than the screen is not full screen")
        // 같은 크기의 화면 두 개가 나란히 있으면 크기만으로는 구별되지 않는다.
        let twin = CGRect(x: 1440, y: 0, width: 1440, height: 900)
        let twinFull = Info(bounds: CGRect(x: 1440, y: 0, width: 1440, height: 900), layer: 0, ownerPID: other)
        precondition(FullScreenCover.covers(screenFrame: twin, primaryHeight: 900, windows: [twinFull], excluding: own)
                     && !FullScreenCover.covers(screenFrame: primary, primaryHeight: 900, windows: [twinFull], excluding: own),
                     "full screen on a same-size neighbour leaves this display free")

        // 맨 앞 앱의 창은 자기 화면에 대해서만 답하고, 다른 화면은 창 목록에 맡긴다.
        typealias Focused = FullScreenCover.FocusedWindow
        let focusedOnTwin = Focused(fullScreen: true, frame: CGRect(x: 1440, y: 0, width: 1440, height: 900))
        precondition(FullScreenCover.focusedWindowAnswer(focusedOnTwin, screenFrame: primary, primaryHeight: 900) == nil,
                     "a full-screen app on another display does not hold back a window on this one")
        precondition(FullScreenCover.focusedWindowAnswer(focusedOnTwin, screenFrame: twin, primaryHeight: 900) == true,
                     "a full-screen app on this display holds the window back")
        let normalOnPrimary = Focused(fullScreen: false, frame: CGRect(x: 100, y: 100, width: 800, height: 600))
        precondition(FullScreenCover.focusedWindowAnswer(normalOnPrimary, screenFrame: primary, primaryHeight: 900) == false,
                     "a normal window on this display leaves it free")
        precondition(FullScreenCover.focusedWindowAnswer(normalOnPrimary, screenFrame: twin, primaryHeight: 900) == nil,
                     "a normal window elsewhere says nothing about a video filling this display")
        precondition(FullScreenCover.focusedWindowAnswer(Focused(fullScreen: true, frame: nil), screenFrame: primary,
                                                         primaryHeight: 900) == true,
                     "without a frame the full-screen flag still answers")
    }

    @MainActor
    private static func testOpeningResizeDoesNotAnimate() {
        let suite = "deepK.window-presentation-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let window = ResizeRecordingWindow(
            contentRect: NSRect(origin: .zero, size: WindowPresentation.smallSize),
            styleMask: [.titled], backing: .buffered, defer: true
        )
        precondition(!window.isVisible)
        let presentation = WindowPresentation(defaults: defaults, reduceMotion: { false })
        presentation.attach(window)
        presentation.setPreset(.large)
        presentation.applyOnOpen()
        precondition(window.resizeAnimationFlags == [false], "resize completes before a hidden window is ordered forward")
    }

    @MainActor
    private static func testDefaultPolicyAndPersistence() {
        let suite = "deepK.window-presentation-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let presentation = WindowPresentation(defaults: defaults, reduceMotion: { true })
        precondition(presentation.openPreset == .last)
        precondition(presentation.lastSize == WindowPresentation.smallSize)
        precondition(presentation.openingSize == WindowPresentation.smallSize)
        precondition(presentation.preview() == WindowPresentation.smallSize)

        presentation.setOpeningPreference(.large)
        precondition(presentation.openingPreference == WindowPresentation.OpeningPreference.large)
        precondition(presentation.openingSize == WindowPresentation.largeSize)
        precondition(presentation.currentSizeLabel == "작게")
        precondition(presentation.currentSize == WindowPresentation.smallSize,
                     "Changing the next-open policy must not resize the current window")

        let restored = WindowPresentation(defaults: defaults, reduceMotion: { true })
        precondition(restored.openPreset == .large)
        precondition(restored.lastSize == WindowPresentation.smallSize)
    }

    @MainActor
    private static func testManualResizeAndPreviewPolicy() {
        let suite = "deepK.window-presentation-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let presentation = WindowPresentation(defaults: defaults, reduceMotion: { true })
        presentation.setPreset(.large)
        let custom = NSRect(x: 120, y: 280, width: 610, height: 410)
        presentation.didResize(custom)
        precondition(presentation.lastSize == custom.size)
        precondition(presentation.currentFrame == custom)
        precondition(presentation.preview() == custom.size,
                     "An existing manually sized window is preserved by preview")

        let restored = WindowPresentation(defaults: defaults, reduceMotion: { true })
        precondition(restored.openPreset == .large)
        precondition(restored.lastSize == custom.size,
                     "Manual size is persisted independently of the opening preset")
        precondition(restored.preview() == WindowPresentation.smallSize,
                     "A newly created preview starts small even with always-large opening policy")
    }

    @MainActor
    private static func testToggleAndLayoutThreshold() {
        let suite = "deepK.window-presentation-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let presentation = WindowPresentation(defaults: defaults, reduceMotion: { true })
        precondition(!presentation.isExpanded)
        precondition(presentation.toggleSize() == WindowPresentation.largeSize)
        precondition(presentation.isExpanded)
        precondition(presentation.lastSize == WindowPresentation.largeSize)
        precondition(presentation.toggleSize() == WindowPresentation.smallSize)
        precondition(!presentation.isExpanded)

        precondition(!WindowPresentation.isExpanded(width: 719))
        precondition(WindowPresentation.isExpanded(width: 720))
        precondition(WindowPresentation.isExpanded(width: 721))
        precondition(WindowPresentation.sizeMode(for: WindowPresentation.smallSize) == .small)
        precondition(WindowPresentation.sizeMode(for: WindowPresentation.largeSize) == .large)
        precondition(WindowPresentation.sizeMode(for: CGSize(width: 721, height: 420)) == .custom)
    }

    @MainActor
    private static func testClampingRetainsTopLeft() {
        let visible = NSRect(x: 40, y: 70, width: 1_000, height: 700)
        let inside = NSRect(x: 180, y: 240, width: 500, height: 400)
        let retained = WindowPresentation.clampedFrame(inside, within: visible)
        precondition(retained.minX == inside.minX)
        precondition(retained.maxY == inside.maxY)
        precondition(retained.size == inside.size)

        let offscreen = NSRect(x: 900, y: 20, width: 300, height: 800)
        let clamped = WindowPresentation.clampedFrame(offscreen, within: visible)
        precondition(clamped.maxX <= visible.maxX)
        precondition(clamped.minX >= visible.minX)
        precondition(clamped.minY >= visible.minY)
        precondition(clamped.maxY <= visible.maxY)
        precondition(clamped.maxY == visible.maxY,
                     "An oversized frame is fitted using its top edge")
    }
}
