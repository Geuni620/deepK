import AppKit
import SwiftUI

/// One horizontal inset per window size for the text of both panes, the divider between them (small window), the
/// header and the footer, so the source rule, the result line and the divider start and end together.
enum TranslationLayout {
    static func textInset(expanded: Bool) -> CGFloat { expanded ? 28 : 18 }
}

struct TranslationView: View {
    @State private var model = AppModel.shared
    /// Owned here so the footer's '↓ 새 번역 보기' can scroll the result pane.
    @State private var scrollProxy = ResultScrollProxy()
    /// Whether the result pane shows text, parsed once per result for the pane and the footer.
    @State private var presence = ResultTextPresence()
    @State private var swapFlash = false
    @State private var swapFlashGeneration = 0

    private var store: TranslationStore { model.store }

    var body: some View {
        GeometryReader { bounds in
            let expanded = bounds.size.width >= 720
            VStack(spacing: 0) {
                header(expanded: expanded, width: bounds.size.width)
                #if DEEPK_IMAGE_TRANSLATION || DEEPK_IMAGE_TRANSLATION_POC
                NativeImageToolbar(app: model)
                if model.imageInput.isActive {
                    NativeImageProgressHeader(input: model.imageInput)
                    Divider()
                }
                #endif
                if expanded { Divider() }
                GeometryReader { content in
                    let sourceHeight = expanded ? content.size.height : max(64, (content.size.height - 1) * 0.38)
                    let paneWidth = expanded ? (content.size.width - 1) / 2 : content.size.width
                    let layout = expanded ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                    // 같은 뷰의 배치만 바꿔 편집기·스크롤의 식별자를 유지한다.
                    layout {
                        sourcePane(expanded: expanded)
                            .frame(width: paneWidth, height: sourceHeight)
                        Rectangle().fill(Color(nsColor: .separatorColor))
                            .frame(width: expanded ? 1 : max(0, content.size.width - 2 * TranslationLayout.textInset(expanded: false)),
                                   height: expanded ? content.size.height : 1)
                        ResultPane(model: model, expanded: expanded, scrollProxy: scrollProxy, presence: presence)
                            .frame(width: paneWidth,
                                   height: expanded ? content.size.height : max(0, content.size.height - sourceHeight - 1))
                    }
                }
                // The panes run down to one divider over one fixed footer: no row appears or disappears around the text.
                Divider()
                #if DEEPK_IMAGE_TRANSLATION || DEEPK_IMAGE_TRANSLATION_POC
                if model.imageInput.isActive {
                    NativeImageFooter(app: model).frame(height: 44)
                } else {
                    FooterBar(model: model, expanded: expanded, scrollProxy: scrollProxy, presence: presence).frame(height: expanded ? 44 : 40)
                }
                #else
                FooterBar(model: model, expanded: expanded, scrollProxy: scrollProxy, presence: presence).frame(height: expanded ? 44 : 40)
                #endif
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .onExitCommand { if !store.isComposing { model.hideAndRestore() } }
        .onChange(of: store.status) { _, _ in model.resultDidChange() }
    }

    private func header(expanded: Bool, width: CGFloat) -> some View {
        HStack(spacing: 0) {
            if expanded {
                HStack(spacing: 8) {
                    Menu {
                        directionOptions
                    } label: { Text(sourceLanguageTitle) }
                    .menuStyle(.borderlessButton).fixedSize().modifier(SwapFlash(on: swapFlash))
                    if imageLanguages == nil { swapButton }
                    Spacer(minLength: 0)
                }.padding(.horizontal, TranslationLayout.textInset(expanded: true)).frame(width: (width - 1) / 2)
                Divider().frame(width: 1)
                HStack {
                    Menu { targetOptions } label: { Text(targetLanguageTitle) }.menuStyle(.borderlessButton).fixedSize()
                        .modifier(SwapFlash(on: swapFlash))
                    Spacer(minLength: 8)
                    windowControls(expanded: true)
                }.padding(.horizontal, TranslationLayout.textInset(expanded: true)).frame(width: (width - 1) / 2)
            } else {
                HStack(spacing: 10) {
                    Menu { directionOptions } label: { Text(sourceLanguageTitle) }
                        .menuStyle(.borderlessButton).fixedSize().modifier(SwapFlash(on: swapFlash))
                    if imageLanguages == nil { swapButton } else { Text("→") }
                    Menu { targetOptions } label: { Text(targetLanguageTitle) }
                        .menuStyle(.borderlessButton).fixedSize().modifier(SwapFlash(on: swapFlash))
                    Spacer(minLength: 4)
                    windowControls(expanded: false)
                }.padding(.horizontal, TranslationLayout.textInset(expanded: false))
            }
        }.font(.system(size: 12)).foregroundStyle(.secondary).frame(height: 40)
    }

    private var imageLanguages: (source: String?, target: String?)? {
        #if DEEPK_IMAGE_TRANSLATION || DEEPK_IMAGE_TRANSLATION_POC
        if model.imageInput.isActive { return (model.imageInput.sourceLanguage, model.imageInput.targetLanguage) }
        #endif
        return nil
    }

    private var sourceLanguageTitle: String {
        if let image = imageLanguages { return image.source.flatMap(TranslationLanguage.init(rawValue:))?.title ?? DKLocalized("원문") }
        if let source = store.sourceOverride { return source.title }
        if store.direction == .englishToKorean { return "English" }
        if store.direction == .koreanToEnglish { return "한국어" }
        return DKLocalized("자동") + " · " + (store.displayedSourceLanguage?.title ?? DKLocalized("원문"))
    }

    private var targetLanguageTitle: String {
        if let image = imageLanguages { return image.target.flatMap(TranslationLanguage.init(rawValue:))?.title ?? DKLocalized("번역") }
        return store.targetOverride?.title ?? store.displayedTargetLanguage?.title ?? store.defaultTarget.title
    }

    /// ⇄ next to the source language: flips the pair (and a finished result's text) in place.
    private var swapButton: some View {
        LanguageSwapButton(action: swapLanguages).disabled(!store.canSwapLanguages)
    }

    /// Both language names turn blue for a moment, so the reader sees what flipped.
    private func swapLanguages() {
        store.swapLanguages()
        store.saveLanguageSettings(to: .standard)
        swapFlashGeneration &+= 1
        let generation = swapFlashGeneration
        withAnimation(.easeOut(duration: 0.12)) { swapFlash = true }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            guard generation == swapFlashGeneration else { return }
            withAnimation(.easeOut(duration: 0.3)) { swapFlash = false }
        }
    }

    private func selectLanguages(source: TranslationLanguage?, target: TranslationLanguage?) {
        store.setLanguages(source: source, target: target)
        store.saveLanguageSettings(to: .standard)
    }

    private var legacyImageDirections: some View {
        Group {
            Button(DKLocalized("자동 · 한국어 ↔ English")) { model.changeDirection(.automatic) }
            Button("English → 한국어") { model.changeDirection(.englishToKorean) }
            Button("한국어 → English") { model.changeDirection(.koreanToEnglish) }
        }
    }

    private var directionOptions: some View {
        Group {
            if imageLanguages != nil {
                legacyImageDirections
            } else {
                Button(DKLocalized("자동")) { selectLanguages(source: nil, target: store.targetOverride) }
                ForEach(TranslationLanguage.selectable, id: \.rawValue) { language in
                    Button(language.title) { selectLanguages(source: language, target: store.targetOverride) }
                }
            }
        }
    }

    private var targetOptions: some View {
        Group {
            if imageLanguages != nil {
                legacyImageDirections
            } else {
                Button(DKLocalized("기본 대상 언어")) { selectLanguages(source: store.sourceOverride, target: nil) }
                ForEach(TranslationLanguage.selectable, id: \.rawValue) { language in
                    Button(language.title) { selectLanguages(source: store.sourceOverride, target: language) }
                }
            }
        }
    }

    private func windowControls(expanded: Bool) -> some View {
        HStack(spacing: 10) {
            #if DEEPK_IMAGE_TRANSLATION || DEEPK_IMAGE_TRANSLATION_POC
            if model.imageInput.isActive {
                Button { ImagePOCIntegration.shared.cancelImport(); model.imageInput.clear() } label: { Image(systemName: "xmark") }.accessibilityLabel(DKLocalized("입력 이미지 지우기"))
            }
            #endif
            if !store.sourceText.isEmpty {
                Button { model.edit("", composing: false) } label: { Image(systemName: "xmark") }
                    .accessibilityLabel(DKLocalized("원문 지우기"))
            }
            Button { model.toggleWindowSize() } label: {
                Image(systemName: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
            }
            .accessibilityLabel(expanded ? DKLocalized("작게 보기") : DKLocalized("크게 보기"))
            .help(DKFormat("%1$@ 보기 · ⌘⇧E", expanded ? "작게" : "크게"))
            Button { model.presentSettingsWindow() } label: { Image(systemName: "gearshape") }
                .accessibilityLabel(DKLocalized("설정"))
        }.buttonStyle(.plain)
    }

    @ViewBuilder private func sourcePane(expanded: Bool) -> some View {
        #if DEEPK_IMAGE_TRANSLATION || DEEPK_IMAGE_TRANSLATION_POC
        if model.imageInput.isActive {
            NativeImageSource(input: model.imageInput)
        } else { textSourcePane(expanded: expanded) }
        #else
        textSourcePane(expanded: expanded)
        #endif
    }

    private func textSourcePane(expanded: Bool) -> some View {
        ZStack(alignment: .topLeading) {
            SourceEditor(text: store.sourceText, fontSize: expanded ? 14 : 13,
                         boundaryLines: store.sourceBoundaryLines,
                         findBoundaryLines: { IncrementalTranslationPlanner.boundaryLineRanges(in: $0) },
                         proxy: model.sourceEditor,
                         onEdit: { model.edit($0, composing: $1) }, onEscape: { model.hideAndRestore() })
            if store.sourceText.isEmpty {
                #if DEEPK_IMAGE_TRANSLATION || DEEPK_IMAGE_TRANSLATION_POC
                Text(DKLocalized("문장을 입력하거나 글·이미지를 선택하고 ⌘C를 두 번 누르세요"))
                    .font(.system(size: expanded ? 14 : 13)).foregroundStyle(.tertiary)
                    .padding(.top, 5).allowsHitTesting(false)
                #else
                Text(DKLocalized("문장을 입력하거나 다른 앱에서 ⌘C를 두 번 누르세요"))
                    .font(.system(size: expanded ? 14 : 13)).foregroundStyle(.tertiary)
                    .padding(.top, 5).allowsHitTesting(false)
                #endif
            }
        }
        .padding(.horizontal, TranslationLayout.textInset(expanded: expanded))
        .padding(.top, expanded ? 15 : 0)
        .padding(.bottom, expanded ? 12 : 0)
    }
}

/// The translation surface. Its state lives in the window's footer; only while there is no text yet does the state
/// appear here, where the text will appear. Nothing sits below the text, so appended translation cannot move what is
/// being read.
private struct ResultPane: View {
    let model: AppModel
    let expanded: Bool
    let scrollProxy: ResultScrollProxy
    let presence: ResultTextPresence

    private var store: TranslationStore { model.store }

    var body: some View {
        #if DEEPK_IMAGE_TRANSLATION || DEEPK_IMAGE_TRANSLATION_POC
        if model.imageInput.isActive {
            NativeImageResult(input: model.imageInput)
        } else { textResult }
        #else
        textResult
        #endif
    }

    private var textResult: some View {
        let content = store.resultContent
        return TranslationResultTextView(content: content, lineSpacing: expanded ? 6 : 3, display: model.resultDisplay, proxy: scrollProxy,
                                  menuActions: [wholeDocumentRetranslation])
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .topLeading) {
                if !presence.showsText(content) { EmptyResultStatus(model: model) }
            }
            .padding(.horizontal, TranslationLayout.textInset(expanded: expanded))
            .padding(.top, expanded ? 20 : 10)
            // The bottom matches the source pane's, so both panes end on one line above the divider.
            .padding(.bottom, expanded ? 12 : 10)
    }

    /// In the result text's own right-click menu (a SwiftUI `.contextMenu` would never open over the text).
    private var wholeDocumentRetranslation: ResultMenuAction {
        ResultMenuAction(title: DKLocalized("전체 다시 번역"),
                         isEnabled: { [model] in model.canRetranslateWholeDocument },
                         perform: { [model] in model.retranslateWholeDocument() })
    }
}

/// Reads the pane's state apart from `ResultPane`, so the text view is not updated for footer-only changes.
private struct EmptyResultStatus: View {
    let model: AppModel

    var body: some View {
        if let line = TranslationFooterState(model: model, resultShowsText: false, newContentBelow: false).pane {
            ResultPaneStatus(line: line)
        }
    }
}

/// The state at the top left of an empty result pane, where the text will appear; the footer does not repeat it.
/// The pane has room, so a long error wraps (up to four lines) instead of ending in '…', and it can be selected.
struct ResultPaneStatus: View {
    let line: TranslationFooterState.Line

    var body: some View {
        StatusLineLabel(line: line, lineLimit: 4)
            .textSelection(.enabled)
            .help(line.text)
            // Wraps where the translation will wrap, before the scroller gutter.
            .padding(.trailing, TextPaneMetrics.scrollerGutter)
    }
}

/// One status line in 12pt secondary text. The words start at the same x whether or not they spin: the spinner
/// follows the text, so '입력 중…' → '번역 중…' does not move them.
struct StatusLineLabel: View {
    let line: TranslationFooterState.Line
    var lineLimit = 1

    var body: some View {
        HStack(spacing: 6) {
            if line.isWarning { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            Text(line.text)
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .lineLimit(lineLimit).truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: lineLimit > 1)
            if line.showsProgress { ProgressView().controlSize(.small) }
        }
        .frame(minHeight: 16)
    }
}

/// The window's one footer bar, fixed in height. Left: one status line, or nothing until the pointer rests there and
/// reveals the provider, model and time. Right: the contextual text action, then 삽입 and 복사.
private struct FooterBar: View {
    let model: AppModel
    let expanded: Bool
    let scrollProxy: ResultScrollProxy
    let presence: ResultTextPresence
    @State private var showsFullStatus = false
    @State private var hovering = false

    private var store: TranslationStore { model.store }
    private var canCopy: Bool { model.captureMessage == nil && store.canCopy }

    var body: some View {
        let state = TranslationFooterState(model: model, resultShowsText: presence.showsText(store.resultContent),
                                           newContentBelow: scrollProxy.hint != .hidden)
        HStack(spacing: 12) {
            statusSlot(state)
            if let action = state.action { actionButton(action) }
            HStack(spacing: 8) {
                if model.canInsert {
                    Button(DKLocalized("삽입")) { Task { await model.insertResult() } }
                        .buttonStyle(PillButtonStyle(prominent: false))
                        .disabled(model.inserting)
                }
                copyButton
            }
        }
        // Left edge on the source text, right edge on the result text.
        .padding(.horizontal, TranslationLayout.textInset(expanded: expanded))
        .onChange(of: state.status == nil) { _, empty in
            if empty { showsFullStatus = false }
        }
    }

    private func statusSlot(_ state: TranslationFooterState) -> some View {
        ZStack(alignment: .leading) {
            if let line = state.status {
                Button { showsFullStatus.toggle() } label: { StatusLineLabel(line: line) }
                .buttonStyle(.plain)
                .help(state.detail)
                .popover(isPresented: $showsFullStatus) {
                    Text(line.text).font(.system(size: 12)).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(14).frame(width: 300, alignment: .leading)
                }
            } else {
                Text(state.detail)
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
                    .lineLimit(1).truncationMode(.middle)
                    .opacity(hovering ? 1 : 0)
                    .help(ifPresent: state.detailHasElapsedTime ? DKLocalized("입력 또는 두 번째 복사부터 전체 번역 완료까지의 시간") : nil)
                    .accessibilityLabel(state.detail)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        // Not `.onHover`: ⌘C twice shows the window without activating deepK, and the detail must not wait for a click.
        .background(PointerHover { hovering = $0 })
        .animation(.easeOut(duration: 0.15), value: hovering)
    }

    /// A copy is confirmed where it was pressed: the pill reads '복사됨' for about two seconds. It keeps the width of
    /// the longer label, so nothing beside it moves.
    private var copyButton: some View {
        let confirmed = model.copyConfirmed && canCopy
        return Button(action: model.copyResult) {
            ZStack {
                Text(DKLocalized("복사됨")).hidden()
                Text(confirmed ? DKLocalized("복사됨") : DKLocalized("복사"))
            }
        }
        .buttonStyle(PillButtonStyle(prominent: true))
        .disabled(!canCopy)
        .accessibilityLabel(confirmed ? DKLocalized("복사됨") : DKLocalized("복사"))
        // Why 삽입 is missing, for an invocation that cannot insert.
        .help(ifPresent: model.insertionNote)
    }

    @ViewBuilder private func actionButton(_ action: TranslationFooterState.Action) -> some View {
        switch action {
        case .connectProvider:
            textAction(DKLocalized("번역 제공자 연결 설정")) { model.presentSettingsWindow() }
        case .reconnectProvider:
            textAction(DKLocalized("다시 로그인…")) { model.reconnectSelectedProvider() }
        case .retranslate(let enabled):
            textAction(DKLocalized("다시 번역"), enabled: enabled) { model.retranslateSelection() }
        case .retry:
            textAction(DKLocalized("다시 시도")) { model.retry() }
        case .revealNewContent:
            textAction(DKLocalized("↓ 새 번역 보기")) { scrollProxy.revealNewContent() }
                .accessibilityLabel(DKLocalized("아래에 추가된 번역으로 이동"))
        case .retranslateWholeDocument(let enabled):
            textAction(DKLocalized("전체 다시 번역"), enabled: enabled) { model.retranslateWholeDocument() }
        }
    }

    private func textAction(_ title: String, enabled: Bool = true, perform: @escaping @MainActor () -> Void) -> some View {
        Button(title, action: perform)
            .buttonStyle(.borderless)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(enabled ? Color.accentColor : Color(nsColor: .tertiaryLabelColor))
            .disabled(!enabled)
            .fixedSize()
    }
}

/// 삽입 and 복사 share height, radius and type. 복사 is the dark primary pill, 삽입 the light grey secondary one;
/// a disabled pill drops to a faint fill and faint text.
private struct PillButtonStyle: ButtonStyle {
    let prominent: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(foreground)
            .padding(.horizontal, 12)
            .frame(height: 24)
            .background(fill(pressed: configuration.isPressed), in: shape)
            .contentShape(shape)
    }

    private var foreground: Color {
        guard isEnabled else { return Color(nsColor: .tertiaryLabelColor) }
        return prominent ? .white : Color(nsColor: .labelColor)
    }

    private func fill(pressed: Bool) -> Color {
        // The window is always light (aqua), so black at a low opacity reads as light grey.
        guard isEnabled else { return .black.opacity(0.05) }
        if prominent { return Color(red: 0.114, green: 0.114, blue: 0.122).opacity(pressed ? 0.78 : 1) }
        return .black.opacity(pressed ? 0.13 : 0.07)
    }
}

extension TranslationFooterState {
    /// The footer's inputs from the app. The label names the shown result's own model, so it survives a provider change.
    @MainActor init(model: AppModel, resultShowsText: Bool, newContentBelow: Bool) {
        let store = model.store
        var input = Input()
        input.captureMessage = model.captureMessage
        input.feedback = model.feedback
        input.feedbackIsStanding = model.feedbackIsShortcutFailure
        input.status = store.status
        input.canCopy = store.canCopy
        input.hasPartialResult = store.hasPartialResult
        input.isShowingSupersededText = store.isShowingSupersededText
        input.connecting = model.connecting
        input.requiresRetranslation = model.requiresRetranslation
        input.engineReady = store.engineReady
        input.isComposing = store.isComposing
        input.shortcutMessage = model.shortcutMessage
        input.resultShowsText = resultShowsText
        input.newContentBelow = newContentBelow
        input.modelLabel = store.resultModelLabel ?? model.requestModelLabel ?? "\(model.selectedProvider.title) · \(model.selectedModel)"
        input.elapsedMilliseconds = model.elapsedMilliseconds
        input.resultWasCached = store.lastResultWasCached
        input.unresolvedEcho = store.outputNotice == .unresolvedEcho
        input.isRetryingAfterEcho = store.isRetryingAfterEcho
        input.canRetranslateWholeDocument = model.canRetranslateWholeDocument
        // 연결됐던 로그인을 잃었거나 CLI가 만료를 직접 알렸을 때만 바로 다시 로그인하게 한다.
        // 처음 쓰는 사용자와 이미 로그인을 기다리는 중이면 기존 동작(설정 열기 등)을 두어,
        // 같은 로그인을 겹쳐 열거나 설정 화면과 다른 버튼을 보이지 않는다.
        if case .authenticationRequired = model.selectedProviderState,
           model.shouldOfferReconnect(model.selectedProvider),
           !model.providerAwaitingConfirmation.contains(model.selectedProvider) {
            input.providerNeedsLogin = true
        }
        self.init(input)
    }
}

private extension TranslationStore {
    /// What the result pane draws. The footer reads the same to know whether the pane shows any text.
    var resultContent: TranslationResultContent {
        let shown = display
        return TranslationResultContent(
            identity: shown.identity, text: shown.text ?? "", tailStart: shown.tailStart,
            isStreaming: status == .translating, isStale: shown.isStale, inline: shown.inline,
            sourceFences: resultFenceStyle, unitBreaks: shown.unitBreaks
        )
    }
}

/// Whether the result pane shows any text. The pane and the footer both ask on every streamed chunk; the answer is
/// parsed once per text. A draft that is only an opening fence shows nothing yet.
@MainActor final class ResultTextPresence {
    private var last: (text: String, streaming: Bool, inline: InlineOptions, shows: Bool)?
    private(set) var parses = 0

    func showsText(_ content: TranslationResultContent) -> Bool {
        let streaming = content.endsInDraft
        if let last, last.streaming == streaming, last.inline == content.inline, last.text == content.text { return last.shows }
        parses += 1
        let shows = !TranslationMarkup(content.text, streaming: streaming, inline: content.inline).displayText.isEmpty
        last = (content.text, streaming, content.inline, shows)
        return shows
    }
}

/// Reports the pointer entering and leaving, also while deepK is inactive.
private struct PointerHover: NSViewRepresentable {
    var onChange: (Bool) -> Void

    func makeNSView(context: Context) -> HoverTrackingView { HoverTrackingView() }

    func updateNSView(_ view: HoverTrackingView, context: Context) {
        view.onChange = onChange
    }
}

/// An `.activeAlways` tracking area: ⌘C twice shows the window without activating deepK, and SwiftUI's hover is not
/// promised there. The view never takes clicks.
final class HoverTrackingView: NSView {
    var onChange: ((Bool) -> Void)?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { onChange?(true) }
    override func mouseExited(with event: NSEvent) { onChange?(false) }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private extension View {
    /// A tooltip only when there is something to say.
    @ViewBuilder func help(ifPresent text: String?) -> some View {
        if let text { help(text) } else { self }
    }
}

/// The language swap: one plain icon, a light background under the pointer, ⌘⇧S while the window is key.
private struct LanguageSwapButton: View {
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.left.arrow.right")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(hovering && isEnabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(hovering && isEnabled ? 0.08 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.4)
        .onHover { hovering = $0 }
        .help(DKLocalized("언어 맞바꾸기") + "  ⌘⇧S")
        .accessibilityLabel(DKLocalized("언어 맞바꾸기"))
        .keyboardShortcut("s", modifiers: [.command, .shift])
    }
}

/// A brief accent tint behind a language name after a swap.
private struct SwapFlash: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 4).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.accentColor.opacity(on ? 0.16 : 0)))
            .padding(.horizontal, -4).padding(.vertical, -1)
    }
}
