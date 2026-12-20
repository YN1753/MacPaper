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
    public var onScreenScaleChanged: ((CGFloat, CGSize) -> Void)?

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
        self.displayID = resolvedID

        let container = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.black.cgColor
        container.layer?.masksToBounds = true
        container.layer?.contentsScale = screen.backingScaleFactor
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
        let scale = screen.backingScaleFactor
        self.setFrame(screen.frame, display: true)
        containerView.frame = NSRect(origin: .zero, size: screen.frame.size)
        containerView.layer?.contentsScale = scale
        if let current = currentContentView {
            current.frame = containerView.bounds
            current.layer?.contentsScale = scale
            current.needsLayout = true
            current.layoutSubtreeIfNeeded()
        }
        onScreenScaleChanged?(scale, screen.frame.size)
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
        if let scale = screen?.backingScaleFactor {
            subview.layer?.contentsScale = scale
        }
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

        let workspaceNames: [Notification.Name] = [
            NSWorkspace.activeSpaceDidChangeNotification,
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification
        ]
        for name in workspaceNames {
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
