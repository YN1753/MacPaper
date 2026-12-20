import AppKit
import CoreGraphics
import Foundation
import MacPaperCore

private final class DesktopWindowObserverBox: @unchecked Sendable {
    var defaultObservers: [NSObjectProtocol] = []
    var workspaceObservers: [NSObjectProtocol] = []

    func removeAll() {
        let defaultCenter = NotificationCenter.default
        let wsCenter = NSWorkspace.shared.notificationCenter
        for observer in defaultObservers {
            defaultCenter.removeObserver(observer)
        }
        for observer in workspaceObservers {
            wsCenter.removeObserver(observer)
        }
        defaultObservers.removeAll()
        workspaceObservers.removeAll()
    }

    deinit {
        removeAll()
    }
}

@MainActor
public final class DesktopWindow: NSWindow {
    public private(set) var displayID: CGDirectDisplayID
    public private(set) var currentContentView: NSView?
    public private(set) var targetBackingScaleFactor: CGFloat
    public private(set) var targetSize: CGSize
    public var onScreenScaleChanged: ((CGFloat, CGSize) -> Void)?
    public var onActiveSpaceChanged: (() -> Void)?

    private let containerView: NSView
    private let observerBox = DesktopWindowObserverBox()
    private var pendingCleanups: [ObjectIdentifier: () -> Void] = [:]
    private var transitionGeneration: UInt64 = 0
    private var isTornDown: Bool = false

    /// Strictly above macOS 14–27 `WallpaperAgent` (`-2147483625`) & `WindowManager` (`-2147483622`),
    /// and strictly below Finder desktop icons (`-2147483603`).
    public static var desktopLevel: NSWindow.Level {
        NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) - 1)
    }

    public init(screen: NSScreen) {
        let resolvedID = screen.displayID ?? CGMainDisplayID()
        let scale = max(1.0, screen.backingScaleFactor)
        self.displayID = resolvedID
        self.targetBackingScaleFactor = scale
        self.targetSize = screen.frame.size

        let container = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        container.wantsLayer = true
        if let layer = container.layer {
            layer.isOpaque = true
            layer.backgroundColor = NSColor.black.cgColor
            layer.masksToBounds = true
            layer.contentsScale = scale
            layer.shouldRasterize = false
            layer.drawsAsynchronously = false
        }
        container.autoresizingMask = [.width, .height]
        self.containerView = container

        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )

        self.level = Self.desktopLevel
        self.ignoresMouseEvents = true
        self.isOpaque = true
        self.hasShadow = false
        self.backgroundColor = .black
        self.isReleasedWhenClosed = false
        self.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        self.animationBehavior = .none
        self.hidesOnDeactivate = false
        self.displaysWhenScreenProfileChanges = true
        self.isMovable = false
        self.isMovableByWindowBackground = false
        self.titleVisibility = .hidden
        self.titlebarAppearsTransparent = true

        self.contentView = container
        self.setFrame(screen.frame, display: true)

        registerObservers()
    }

    override public var canBecomeKey: Bool { false }
    override public var canBecomeMain: Bool { false }

    public func bind(to screen: NSScreen) {
        guard !isTornDown else { return }
        if let id = screen.displayID {
            self.displayID = id
        }
        let scale = max(1.0, screen.backingScaleFactor)
        let size = screen.frame.size
        let frameChanged = self.frame != screen.frame
        let scaleChanged = abs(self.targetBackingScaleFactor - scale) > 0.001 || self.targetSize != size

        self.targetBackingScaleFactor = scale
        self.targetSize = size

        if frameChanged {
            self.setFrame(screen.frame, display: true)
        }
        containerView.frame = NSRect(origin: .zero, size: size)
        if let layer = containerView.layer {
            layer.contentsScale = scale
            layer.isOpaque = true
            layer.shouldRasterize = false
            layer.drawsAsynchronously = false
        }
        if let current = currentContentView {
            current.frame = containerView.bounds
            if let layer = current.layer {
                layer.contentsScale = scale
                layer.shouldRasterize = false
                layer.drawsAsynchronously = false
            }
            if frameChanged || scaleChanged {
                current.needsLayout = true
                current.layoutSubtreeIfNeeded()
            }
        }
        if scaleChanged || frameChanged {
            onScreenScaleChanged?(scale, size)
        }
        ensureDesktopOrder()
    }

    public func ensureDesktopOrder() {
        guard !isTornDown else { return }
        if self.level != Self.desktopLevel {
            self.level = Self.desktopLevel
        }
        self.orderFrontRegardless()
    }

    public func transition(
        to newView: NSView,
        duration: TimeInterval,
        cleanupOldView: (() -> Void)? = nil,
        completion: (() -> Void)? = nil
    ) {
        guard !isTornDown else {
            cleanupOldView?()
            completion?()
            return
        }

        transitionGeneration &+= 1
        let generation = transitionGeneration
        let oldView = currentContentView

        // If the same view instance is already mounted, just ensure layout and finish.
        if oldView === newView {
            pinToContainer(newView)
            newView.alphaValue = 1.0
            ensureDesktopOrder()
            completion?()
            return
        }

        if let oldView, let cleanupOldView {
            let key = ObjectIdentifier(oldView)
            if let existing = pendingCleanups[key] {
                pendingCleanups[key] = {
                    existing()
                    cleanupOldView()
                }
            } else {
                pendingCleanups[key] = cleanupOldView
            }
        }

        pinToContainer(newView)
        newView.wantsLayer = true
        if let layer = newView.layer {
            layer.shouldRasterize = false
            layer.drawsAsynchronously = false
        }

        let clampedDuration = max(0, duration)
        if oldView == nil || clampedDuration <= 0.01 {
            newView.alphaValue = 1.0
            containerView.addSubview(newView)
            if let oldView {
                oldView.removeFromSuperview()
                runCleanup(for: oldView)
            }
            for subview in containerView.subviews where subview !== newView {
                subview.removeFromSuperview()
                runCleanup(for: subview)
            }
            currentContentView = newView
            ensureDesktopOrder()
            completion?()
            return
        }

        // Remove and clean up any lingering intermediate transition views immediately so nothing leaks.
        for subview in containerView.subviews where subview !== oldView {
            subview.removeFromSuperview()
            runCleanup(for: subview)
        }

        newView.alphaValue = 0.0
        if let oldView {
            oldView.wantsLayer = true
            containerView.addSubview(newView, positioned: .above, relativeTo: oldView)
        } else {
            containerView.addSubview(newView)
        }
        currentContentView = newView
        ensureDesktopOrder()

        NSAnimationContext.runAnimationGroup({ [weak newView, weak oldView] context in
            context.duration = clampedDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            context.allowsImplicitAnimation = true
            newView?.animator().alphaValue = 1.0
            oldView?.animator().alphaValue = 0.0
        }, completionHandler: { [weak self, weak oldView, weak newView] in
            Task { @MainActor in
                guard let self else { return }
                if let oldView, oldView !== self.currentContentView {
                    oldView.removeFromSuperview()
                    self.runCleanup(for: oldView)
                }
                if self.transitionGeneration == generation {
                    newView?.alphaValue = 1.0
                    completion?()
                }
            }
        })
    }

    public func clearContent() {
        transitionGeneration &+= 1
        for subview in containerView.subviews {
            subview.removeFromSuperview()
            runCleanup(for: subview)
        }
        drainAllPendingCleanups()
        currentContentView = nil
    }

    public func teardown() {
        guard !isTornDown else { return }
        isTornDown = true
        transitionGeneration &+= 1
        onScreenScaleChanged = nil
        onActiveSpaceChanged = nil
        observerBox.removeAll()
        clearContent()
        orderOut(nil)
        close()
    }

    private func runCleanup(for view: NSView) {
        let key = ObjectIdentifier(view)
        if let cleanup = pendingCleanups.removeValue(forKey: key) {
            cleanup()
        }
    }

    private func drainAllPendingCleanups() {
        let cleanups = Array(pendingCleanups.values)
        pendingCleanups.removeAll()
        for cleanup in cleanups {
            cleanup()
        }
    }

    private func pinToContainer(_ subview: NSView) {
        subview.translatesAutoresizingMaskIntoConstraints = true
        subview.frame = containerView.bounds
        subview.autoresizingMask = [.width, .height]
        subview.layer?.contentsScale = targetBackingScaleFactor
        subview.layer?.shouldRasterize = false
        subview.layer?.drawsAsynchronously = false
    }

    private func registerObservers() {
        let defaultCenter = NotificationCenter.default
        let wsCenter = NSWorkspace.shared.notificationCenter

        observerBox.defaultObservers.append(
            defaultCenter.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.handleScreenParametersChanged()
                }
            }
        )

        observerBox.workspaceObservers.append(
            wsCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self, !self.isTornDown else { return }
                    self.ensureDesktopOrder()
                    self.onActiveSpaceChanged?()
                }
            }
        )

        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            observerBox.workspaceObservers.append(
                wsCenter.addObserver(
                    forName: name,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in
                        self?.ensureDesktopOrder()
                    }
                }
            )
        }
    }

    private func handleScreenParametersChanged() {
        guard !isTornDown else { return }
        if let matchingScreen = NSScreen.screens.first(where: { $0.displayID == self.displayID }) {
            bind(to: matchingScreen)
        }
    }
}
