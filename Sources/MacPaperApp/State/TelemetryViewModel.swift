import AppKit
import Foundation
import MacPaperCore
import MacPaperRenderers

@MainActor
final class TelemetryViewModel: ObservableObject {
    @Published private(set) var snapshot: TelemetrySnapshot = TelemetrySnapshot()

    private let telemetryService: SystemTelemetry
    private weak var coordinator: DesktopWallpaperCoordinator?
    private var timer: Timer?

    init(telemetryService: SystemTelemetry = .shared) {
        self.telemetryService = telemetryService
    }

    deinit {
        timer?.invalidate()
    }

    func start(coordinator: DesktopWallpaperCoordinator) {
        self.coordinator = coordinator
        stop()
        captureNow()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tick()
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func captureNow() {
        let fps = coordinator?.displayFPS ?? [:]
        let next = telemetryService.capture(displayFPS: fps)
        if next != snapshot {
            snapshot = next
        }
    }

    private func tick() {
        // Skip periodic CPU/memory polls when no regular MacPaper window is visible
        // AND no live desktop wallpaper session is running.
        let hasVisibleWindow = NSApp?.windows.contains(where: {
            $0.isVisible && !$0.isMiniaturized && $0.level == .normal
        }) ?? false
        let hasActiveSession = !(coordinator?.sessions.isEmpty ?? true)
        guard hasVisibleWindow || hasActiveSession else { return }
        captureNow()
    }
}
