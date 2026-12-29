import SwiftUI

/// One reload interaction shared by compact address bars and the persistent
/// iPad/macOS sidebar chrome. Local developer pages gain the adjacent menu
/// without forking the control or its feedback animation.
struct BrowserReloadControl: View {
    // MARK: - Variables

    let isLoading: Bool
    let isDeveloperMode: Bool
    let reloadOrStop: () -> Void
    let reload: () -> Void
    let reloadFromOrigin: () -> Void
    let clearCookiesAndReload: () async -> Void
    var isEnabled = true
    var reloadControlSize = CGSize(
        width: CrestLayout.minimumHitTarget,
        height: CrestLayout.minimumHitTarget
    )
    var menuControlSize = CGSize(
        width: CrestLayout.minimumHitTarget,
        height: CrestLayout.minimumHitTarget
    )
    /// How far the menu's control lies over the button's end. Its arrow draws
    /// smaller in a control narrower than it.
    var menuOverlap: CGFloat = 0
    /// How far past the control its presses reach, the button's and its
    /// menu's meeting where they do.
    var pressReach = EdgeInsets()
    var symbolPointSize = BrowserChromeSymbolLabel.defaultPointSize

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var degrees = 0.0
    @State private var activeTurn: UUID?
    @State private var finishingTurn = false
    @State private var holdsFinalArc = false
    @State private var isClearingSiteData = false
    /// Whether the control shows stop, once a load has run long enough to
    /// be seen.
    @State private var showsStop = false
    /// When the page last began to load or stopped, which turned what a
    /// press does.
    @State private var turnedAt: ContinuousClock.Instant?

    var body: some View {
        HStack(spacing: -menuOverlap) {
            Button(action: performPrimaryAction) {
                BrowserReloadFeedbackIcon(
                    degrees: degrees - (holdsFinalArc ? 30 : 0),
                    showsStop: showsStop && (activeTurn == nil || finishingTurn),
                    lateTurn: finishingTurn,
                    pointSize: symbolPointSize
                )
            }
            .buttonStyle(
                CrestReachingButtonStyle(
                    style: CrestChromeButtonStyle(
                        controlSize: reloadControlSize,
                        pressReach: EdgeInsets(
                            top: pressReach.top, leading: pressReach.leading, bottom: pressReach.bottom,
                            trailing: isDeveloperMode ? 0 : pressReach.trailing),
                        surfaceReach: surfaceReach))
            )
            .accessibilityLabel(isLoading ? "Stop" : "Reload")
            .accessibilityIdentifier("reload-control")
            .commandHelp(
                isLoading ? .stopLoading : .reloadPage,
                titled: isLoading ? String(localized: "Stop") : String(localized: "Reload"))

            if isDeveloperMode {
                Menu {
                    Group {
                        Button("Reload", systemImage: "arrow.clockwise") {
                            performAnimatedReload(reload)
                        }
                        .menuKeys(of: .reloadPage)
                        Button(
                            "Reload (Ignore Cache)",
                            systemImage: "arrow.trianglehead.2.clockwise.rotate.90"
                        ) {
                            performAnimatedReload(reloadFromOrigin)
                        }
                        .menuKeys(of: .reloadFromOrigin)
                        Divider()
                        Button(
                            "Clear Cookies and Reload",
                            systemImage: BrowsingDataCategory.siteData.symbol ?? "trash"
                        ) {
                            clearAndReload()
                        }
                        .disabled(isClearingSiteData)
                    }
                    .crestMenuActionLabelStyle()
                } label: {
                    Image(systemName: isClearingSiteData ? "progress.indicator" : "chevron.down")
                        .font(.system(size: min(8, menuControlSize.width), weight: .bold))
                        .frame(
                            width: menuControlSize.width,
                            height: menuControlSize.height
                        )
                        .contentShape(.rect)
                }
                .labelStyle(.titleAndIcon)
                .menuIndicator(.hidden)
                .menuStyle(.button)
                .buttonStyle(CrestChromeButtonStyle(controlSize: menuControlSize, pressReach: menuPressReach))
                .padding(menuPressReach.givenBack)
                .accessibilityLabel("Reload options")
                .accessibilityIdentifier("developer-reload-menu")
                .help("Reload Options")
            }
        }
        .labelStyle(.iconOnly)
        .foregroundStyle(
            isEnabled
                ? Color.secondary
                : Color.secondary.opacity(CrestOpacity.disabledGlyph)
        )
        .disabled(!isEnabled)
        .onChange(of: isLoading) { turnedAt = .now }
        .task(id: isLoading) {
            await showStop(isLoading)
        }
        .onChange(of: reduceMotion) {
            if reduceMotion { cancelTurn() }
        }
        .onDisappear(perform: cancelTurn)
    }

    /// How far past the button its surface draws: under the whole of the
    /// menu's arrow where that lies over the button's end, so its edge never
    /// crosses the arrow.
    private var surfaceReach: EdgeInsets {
        guard isDeveloperMode, menuOverlap > 0 else { return EdgeInsets() }
        return EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: menuControlSize.width - menuOverlap)
    }

    /// How far past the menu's control its presses reach: up to the button's.
    private var menuPressReach: EdgeInsets {
        EdgeInsets(top: pressReach.top, leading: 0, bottom: pressReach.bottom, trailing: pressReach.trailing)
    }

    // MARK: - Actions - Reload and stop

    /// Switches to stop once a load has run for `CrestMotion.stopSymbolDelay`,
    /// and back to reload as soon as it ends.
    private func showStop(_ loading: Bool) async {
        if loading {
            try? await Task.sleep(for: CrestMotion.stopSymbolDelay)
            guard !Task.isCancelled else { return }
        }
        guard showsStop != loading else { return }
        let fade = loading && finishingTurn ? CrestMotion.lateReloadFade : CrestMotion.controlState
        withAnimation(fade.unlessReducingMotion(reduceMotion)) {
            showsStop = loading
            if !loading { holdsFinalArc = false }
        }
    }

    /// Whether the button only just turned to Stop or back, so a press meant
    /// for what it was does nothing.
    private var restsFromTurning: Bool {
        turnedAt.map { ContinuousClock.now - $0 < CrestMotion.reloadPressRest } ?? false
    }

    private func performPrimaryAction() {
        guard !restsFromTurning else { return }
        guard !isLoading else {
            reloadOrStop()
            return
        }
        performAnimatedReload(reloadOrStop)
    }

    private func performAnimatedReload(_ action: () -> Void) {
        beginTurn()
        action()
    }

    private func beginTurn() {
        guard !reduceMotion, activeTurn == nil, !showsStop else { return }
        let turn = UUID()
        activeTurn = turn
        withAnimation(CrestMotion.reloadTurn) {
            degrees += 270
        } completion: {
            guard activeTurn == turn else { return }
            // A late load can crossfade during the last arc without pulling the arrow back.
            let handoff = showsStop
            finishingTurn = !handoff
            withAnimation(CrestMotion.reloadFinish) {
                degrees += 90
                if handoff {
                    holdsFinalArc = true
                    activeTurn = nil
                }
            } completion: {
                guard activeTurn == turn else { return }
                finishingTurn = false
                activeTurn = nil
            }
        }
    }

    private func cancelTurn() {
        withTransaction(Transaction(animation: nil)) {
            activeTurn = nil
            finishingTurn = false
            holdsFinalArc = false
            degrees = 0
        }
    }

    private func clearAndReload() {
        guard !isClearingSiteData else { return }
        isClearingSiteData = true
        beginTurn()
        Task { @MainActor in
            await clearCookiesAndReload()
            isClearingSiteData = false
        }
    }
}

#if DEBUG
    #Preview("Reload, stop, and developer menu") {
        @Previewable @State var loading = false
        VStack {
            BrowserReloadControl(
                isLoading: loading, isDeveloperMode: true, reloadOrStop: { loading.toggle() },
                reload: { loading = true }, reloadFromOrigin: { loading = true }, clearCookiesAndReload: {})
            Toggle("Loading", isOn: $loading)
        }.padding().frame(width: 240)
    }
#endif
