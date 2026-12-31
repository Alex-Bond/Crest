#if CREST_CHROMIUM_HOST
    import SwiftUI

    /// Chromium owns the disclosure lifetime. Keep its flyout in the same
    /// window as the page so it cannot activate a different Space.
    @MainActor
    enum ChromiumFullscreenNotice {
        private struct Card: View {
            let origin: String
            let nested: Bool

            var body: some View {
                HStack(spacing: CrestSpacing.large) {
                    Image(systemName: nested ? "exclamationmark.triangle.fill" : "arrow.up.left.and.arrow.down.right")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(nested ? Color.orange : CrestBrandTheme.accentText)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: CrestSpacing.extraExtraSmall) {
                        if nested {
                            Text("Already in Full Screen").font(.headline)
                        } else {
                            Text("Full Screen").font(.headline)
                        }
                        Text(verbatim: origin)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 260, alignment: .leading)
                    }
                    Divider()
                    HStack(spacing: CrestSpacing.small) {
                        CrestKeyCaps(caps: [KeyCap(text: nil, name: .escape)])
                        if nested {
                            Text("Exit and try again")
                        } else {
                            Text("Exit Full Screen")
                        }
                    }
                    .font(.callout)
                    .fixedSize()
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(CrestSpacing.large)
                .crestFloatingFlyoutStyle(in: .rect(cornerRadius: CrestRadius.panel))
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("fullscreen-notice")
            }
        }

        private final class Host: NSHostingView<Card>, CrestFullscreenNotice {
            override func hitTest(_ point: NSPoint) -> NSView? { nil }

            func dismiss(animated: Bool) {
                if animated, window?.isOnActiveSpace == true {
                    slide(entering: false)
                } else {
                    removeFromSuperview()
                }
            }

            func slide(entering: Bool) {
                guard let layer, let parent = superview, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                else {
                    if !entering { removeFromSuperview() }
                    return
                }
                // Travel past the top edge, including the safe area. Reverse
                // the small overshoot on the way out for a brief anticipation.
                let direction: CGFloat = parent.isFlipped ? -1 : 1
                let outside = parent.isFlipped ? frame.maxY : parent.bounds.height - frame.minY
                let bounce = -5 * direction
                let slide = CAKeyframeAnimation(keyPath: "transform.translation.y")
                slide.values = entering ? [outside * direction, bounce, 0] : [0, bounce, outside * direction]
                slide.keyTimes = entering ? [0, 0.68, 1] : [0, 0.32, 1]
                slide.timingFunctions = [
                    CAMediaTimingFunction(name: entering ? .easeOut : .easeInEaseOut),
                    CAMediaTimingFunction(name: entering ? .easeInEaseOut : .easeIn),
                ]
                slide.duration = entering ? 0.38 : 0.28
                CATransaction.begin()
                if !entering {
                    slide.isRemovedOnCompletion = false
                    slide.fillMode = .forwards
                    CATransaction.setCompletionBlock { [weak self] in
                        MainActor.assumeIsolated { self?.removeFromSuperview() }
                    }
                }
                layer.add(slide, forKey: "fullscreenNotice")
                CATransaction.commit()
            }
        }

        static func show(on parent: NSView, origin: String, nested: Bool) -> any CrestFullscreenNotice {
            let host = Host(rootView: Card(origin: origin, nested: nested))
            host.wantsLayer = true
            host.translatesAutoresizingMaskIntoConstraints = false
            parent.addSubview(host)
            let inset = BrowserRootMetrics.noticeInset
            NSLayoutConstraint.activate([
                host.centerXAnchor.constraint(equalTo: parent.centerXAnchor),
                host.topAnchor.constraint(equalTo: parent.safeAreaLayoutGuide.topAnchor, constant: inset),
                host.widthAnchor.constraint(lessThanOrEqualTo: parent.widthAnchor, constant: -2 * inset),
            ])
            parent.layoutSubtreeIfNeeded()
            host.slide(entering: true)
            return host
        }
    }

    /// Only the engine view travels. Its host can leave and rejoin the original
    /// window as the person switches tabs without hiding the fullscreen page.
    @MainActor
    final class ChromiumFullscreenWindow: NSWindow, BrowserFullscreenShortcutTarget {
        // MARK: - Types

        private struct PlayerOverlay: View {
            let page: BrowserPage
            weak var window: ChromiumFullscreenWindow?

            var body: some View {
                VStack(alignment: .trailing, spacing: 0) {
                    BrowserFullscreenPermission(page: page)
                    if page.isFindPresented {
                        BrowserFindBar(page: page, isPageActive: true)
                            .onDisappear {
                                guard let window, window.isKeyWindow, let renderer = window.renderer else { return }
                                window.makeFirstResponder(renderer)
                            }
                    }
                }
            }
        }

        // MARK: - Variables

        private(set) weak var source: BrowserMacWindow?
        private weak var surface: ChromiumNativePageView?

        private weak var renderer: NSView?
        var hasRenderer: Bool { renderer != nil }
        private weak var loading: NSView?
        private weak var exitControl: NSView?
        private let preview = NSImageView()
        private var capturePending = false
        private var placeholder: NSView?
        private var restoreMoveToActiveSpace = false
        private var entering = false
        private var exiting = false
        private var sourceClosing = false
        private var restore: (() -> Void)?

        override var canBecomeKey: Bool { true }

        var fullscreenShortcutPage: BrowserPage? {
            guard !sourceClosing, !exiting, restore == nil, renderer?.window === self else { return nil }
            return surface?.page?.pageHost
        }

        var extensionPopupAnchor: BrowserExtensionPopupAnchor {
            let inset = BrowserRootMetrics.noticeInset
            let point = CGPoint(x: frame.maxX - inset, y: frame.maxY - inset - (screen?.safeAreaInsets.top ?? 0))
            return BrowserExtensionPopupAnchor(screenPoint: point, sourceWindow: self)
        }

        // MARK: - Initializers

        init(source: BrowserMacWindow, surface: ChromiumNativePageView) {
            self.source = source
            self.surface = surface
            // Size the backing window as well as the renderer before Chromium
            // presents. Resizing it during the Space switch can replace the surface.
            let destination = source.screen?.frame ?? source.frame
            super.init(
                contentRect: destination, styleMask: [.borderless, .resizable], backing: .buffered, defer: false)
            isReleasedWhenClosed = false
            isRestorable = false
            // Leave the backing clear while AppKit slides the new Space into view.
            isOpaque = false
            backgroundColor = .clear
            // Order the player over its source before asking for a Space of
            // its own. A primary window would first switch to the desktop.
            collectionBehavior = source.styleMask.contains(.fullScreen) ? [.fullScreenAuxiliary] : [.fullScreenPrimary]
            tabbingMode = .disallowed
            delegate = self
        }

        // MARK: - Actions - Presentation

        // Reservation runs before Chromium applies the fullscreen layout.
        // By the time it reports entry, the page may already show just the player.
        func captureSourcePage() {
            guard let page = surface?.page?.pageHost else { return }
            capturePending = true
            page.enginePage.capture(width: 640) { [weak self] data in
                guard let self else { return }
                if let data { preview.image = NSImage(data: data) }
                capturePending = false
                if renderer != nil { beginEntry() }
            }
        }

        func present(_ view: NSView) {
            renderer = view
            guard capturePending else {
                beginEntry()
                return
            }
            // Keep the source attached while the copy is pending. Recover if its reply is lost.
            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(2)) { [weak self] in
                guard let self, capturePending, renderer != nil else { return }
                DiagnosticLog.pages.notice("Fullscreen source capture timed out")
                surface?.page?.fullscreenEntryFailed(self)
            }
        }

        private func beginEntry() {
            guard !sourceClosing, placeholder == nil, let view = renderer, let surface else { return }
            guard surface.window === source, view.superview === surface else {
                surface.page?.fullscreenEntryFailed(self)
                return
            }
            let card = NSView(frame: surface.bounds)
            placeholder = card
            card.autoresizingMask = [.width, .height]
            preview.frame = card.bounds
            preview.imageScaling = .scaleAxesIndependently
            preview.autoresizingMask = [.width, .height]
            card.addSubview(preview)
            addBlur(to: card)
            let control = NSHostingView(
                rootView: Button("Exit Full Screen", systemImage: "arrow.down.right.and.arrow.up.left") {
                    [weak self] in
                    self?.requestDocumentExit()
                }
                .buttonStyle(.crestPrimary)
                .controlSize(.extraLarge)
                .padding()
            )
            let status = NSHostingView(
                rootView: Text("Loading Full Screen…").font(.headline).foregroundStyle(.white).padding()
            )
            loading = status
            exitControl = control
            control.isHidden = true
            status.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(status)
            control.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(control)
            NSLayoutConstraint.activate([
                status.centerXAnchor.constraint(equalTo: card.centerXAnchor),
                status.centerYAnchor.constraint(equalTo: card.centerYAnchor),
                control.centerXAnchor.constraint(equalTo: card.centerXAnchor),
                control.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            ])
            surface.addSubview(card)
            view.window?.makeFirstResponder(nil)
            view.removeFromSuperview()
            let container = NSView(frame: NSRect(origin: .zero, size: frame.size))
            container.clipsToBounds = true
            container.wantsLayer = true
            container.layer?.masksToBounds = true
            view.wantsLayer = true
            view.frame = container.bounds
            view.autoresizingMask = [.width, .height]
            container.addSubview(view)
            if let page = surface.page?.pageHost {
                let overlay = NSHostingView(
                    rootView: PlayerOverlay(page: page, window: self).pagePermissionHost(page.sitePermissionRequests))
                BrowserFullscreenWindowPermission.mount(overlay, on: container)
            }
            contentView = container
            alphaValue = 0
            if let destination = source?.screen?.frame, frame != destination {
                setFrame(destination, display: false, animate: false)
            }
            // Otherwise closing a separate DevTools window can bring the
            // Quick Window's placeholder into the player's Space.
            if let source, source.collectionBehavior.contains(.moveToActiveSpace) {
                source.collectionBehavior.remove(.moveToActiveSpace)
                restoreMoveToActiveSpace = true
            }
            makeKeyAndOrderFront(nil)
            makeFirstResponder(view)
            preparePlayer()
        }

        private func addBlur(to card: NSView) {
            let blur = NSVisualEffectView(frame: card.bounds)
            blur.blendingMode = .withinWindow
            blur.material = .hudWindow
            blur.state = .active
            blur.autoresizingMask = [.width, .height]
            card.addSubview(blur)
        }

        // If AppKit is already switching Spaces, keep the renderer in place
        // until that transition finishes. Otherwise just close the player.
        func restoreAfterExit(_ action: @escaping () -> Void) {
            restore = action
            if !entering, !exiting { completeExit() }
        }

        // AppKit can move the player back to the desktop before it announces
        // fullscreen exit. A disposed page may never receive that notification.
        func hideForSourceClose() {
            sourceClosing = true
            animationBehavior = .none
            alphaValue = 0
        }

        // The fullscreen window may be on another Space. Exit through the
        // document first so Chromium releases exclusive access there.
        func requestDocumentExit() {
            guard !exiting else { return }
            // A closing Peek may still be on Chromium's event stack.
            DispatchQueue.main.async { [weak self] in
                guard let self, !exiting, let page = surface?.page, page.hasFullscreenWindow else { return }
                if !page.exitContentFullscreen() { requestExit() }
            }
        }

        private func requestExit() {
            guard !entering, !exiting, styleMask.contains(.fullScreen) else { return }
            toggleFullScreen(nil)
        }

        private func completeExit() {
            let action = restore
            restore = nil
            action?()
        }

        func finish() {
            renderer = nil
            loading = nil
            restore = nil
            delegate = nil
            // Let AppKit choose the next key window and Space.
            orderOut(nil)
            close()
            if restoreMoveToActiveSpace {
                source?.collectionBehavior.insert(.moveToActiveSpace)
                restoreMoveToActiveSpace = false
            }
            placeholder?.removeFromSuperview()
            placeholder = nil
            contentView = nil
        }

        // MARK: - Actions - Playback

        // Keep the player on the source Space until Chromium presents at the
        // destination size. A cancelled request must never switch Spaces later.
        private func preparePlayer() {
            guard let renderer, let contentView else { return }
            contentView.lay(renderer, over: contentView.bounds)
            renderer.layoutSubtreeIfNeeded()
            observePlayerFrame()
            // A replaced surface can drop its one-shot presentation callback.
            // Re-arm it once on the current compositor without extending the deadline.
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(500)) { [weak self] in
                guard let self, waitingForFrame else { return }
                DiagnosticLog.pages.notice("Retrying fullscreen frame observation")
                observePlayerFrame()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(2)) { [weak self] in
                guard let self, waitingForFrame else { return }
                DiagnosticLog.pages.notice("Fullscreen frame presentation timed out")
                surface?.page?.fullscreenEntryFailed(self)
            }
        }

        private var waitingForFrame: Bool {
            !sourceClosing && loading != nil && !entering && !exiting && restore == nil
        }

        private func observePlayerFrame() {
            guard let size = contentView?.bounds.size else { return }
            surface?.page?.observeFullscreenFrame(size: size) { [weak self] in
                guard let self, waitingForFrame, contentView?.bounds.size == size else { return }
                entering = true
                collectionBehavior = [.fullScreenPrimary]
                toggleFullScreen(nil)
            }
        }
    }

    extension ChromiumFullscreenWindow: NSWindowDelegate {
        // MARK: - Actions - Window delegate

        func customWindowsToEnterFullScreen(for window: NSWindow) -> [NSWindow]? { [self] }

        func window(_ window: NSWindow, startCustomAnimationToEnterFullScreenWithDuration duration: TimeInterval) {
            guard !sourceClosing, restore == nil, !exiting, let layer = contentView?.layer else { return }
            if duration > 0, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                // AppKit can anchor the content layer at a corner. Keep the screen center fixed.
                let scale: CGFloat = 0.8
                let dx = (0.5 - layer.anchorPoint.x) * layer.bounds.width * (1 - scale)
                let dy = (0.5 - layer.anchorPoint.y) * layer.bounds.height * (1 - scale)
                let start = CATransform3DScale(CATransform3DMakeTranslation(dx, dy, 0), scale, scale, 1)
                let zoom = CABasicAnimation(keyPath: "sublayerTransform")
                zoom.fromValue = NSValue(caTransform3D: start)
                zoom.toValue = NSValue(caTransform3D: CATransform3DIdentity)
                zoom.duration = duration
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 0
                fade.toValue = 1
                fade.duration = duration
                let entry = CAAnimationGroup()
                entry.animations = [zoom, fade]
                entry.duration = duration
                entry.timingFunction = CAMediaTimingFunction(name: .easeOut)
                layer.add(entry, forKey: "fullscreenEntry")
            }
            alphaValue = 1
        }

        func windowDidEnterFullScreen(_ notification: Notification) {
            entering = false
            if restore != nil {
                DispatchQueue.main.async { [weak self] in self?.completeExit() }
                return
            }
            guard !sourceClosing else { return }
            contentView?.layer?.removeAnimation(forKey: "fullscreenEntry")
            alphaValue = 1
            backgroundColor = .black
            isOpaque = true
            loading?.removeFromSuperview()
            loading = nil
            exitControl?.isHidden = false
        }

        func windowDidFailToEnterFullScreen(_ window: NSWindow) {
            entering = false
            // AppKit will not deliver a did-exit notification for failed entry.
            surface?.page?.fullscreenEntryFailed(self)
        }

        func customWindowsToExitFullScreen(for window: NSWindow) -> [NSWindow]? { [self] }

        func window(_ window: NSWindow, startCustomAnimationToExitFullScreenWithDuration duration: TimeInterval) {
            // AppKit requires this callback to suppress its default zoom. The window is already hidden.
        }

        func windowWillExitFullScreen(_ notification: Notification) {
            exiting = true
            alphaValue = 0
        }

        func windowDidExitFullScreen(_ notification: Notification) {
            entering = false
            exiting = false
            // Let Chromium observe the transition before changing window routing.
            DispatchQueue.main.async { [weak self] in self?.completeExit() }
        }

        func windowDidFailToExitFullScreen(_ window: NSWindow) {
            if !sourceClosing { alphaValue = 1 }
            exiting = false
            completeExit()
        }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            requestDocumentExit()
            return false
        }
    }
#endif
