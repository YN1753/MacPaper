import Foundation
import Testing
@testable import MacPaperCore

@Suite("PerformanceGovernor")
struct PerformanceGovernorTests {
    private var defaultSettings: PerformanceSettings {
        PerformanceSettings(
            targetFPS: 60,
            throttleFPS: 15,
            onFullscreenApp: .pause,
            onMaximizedWindow: .pause,
            onOtherAppAudio: .mute,
            onBatteryPower: .throttle,
            onLowPowerMode: .pause,
            onScreenSleep: .pause,
            pauseWhileWindowVisible: true
        )
    }

    @Test func noConditionsReturnsContinueAtTargetFPS() {
        let decision = PerformanceGovernor.evaluateRules(
            conditions: GovernorConditions(),
            settings: defaultSettings
        )
        #expect(decision.action == .continuePlaying)
        #expect(decision.reason == nil)
        #expect(decision.effectiveFPS == 60)
        #expect(!decision.shouldMute)
        #expect(!decision.shouldPause)
        #expect(decision.state == .active(fps: 60))
    }

    @Test func rulePrioritySleepBeatsAllOthers() {
        let allOn = GovernorConditions(
            isScreenSleeping: true,
            hasFullscreenApp: true,
            hasMaximizedWindow: true,
            isOtherAppPlayingAudio: true,
            isOnBattery: true,
            isLowPowerMode: true,
            isOwnWindowVisible: true
        )
        let decision = PerformanceGovernor.evaluateRules(conditions: allOn, settings: defaultSettings)
        #expect(decision.action == .pause)
        #expect(decision.reason == "Screen Sleep")
        #expect(decision.effectiveFPS == 0)
        #expect(decision.shouldPause)
        #expect(decision.shouldMute)
        #expect(decision.state == .paused(reason: "Screen Sleep"))
    }

    @Test func rulePriorityFullscreenBeatsMaximizedAndLower() {
        let conditions = GovernorConditions(
            hasFullscreenApp: true,
            hasMaximizedWindow: true,
            isOtherAppPlayingAudio: true,
            isOnBattery: true,
            isLowPowerMode: true,
            isOwnWindowVisible: true
        )
        let decision = PerformanceGovernor.evaluateRules(conditions: conditions, settings: defaultSettings)
        #expect(decision.reason == "Fullscreen App")
        #expect(decision.shouldPause)
    }

    @Test func rulePriorityMaximizedBeatsOwnWindowLowPowerBatteryAudio() {
        let conditions = GovernorConditions(
            hasMaximizedWindow: true,
            isOtherAppPlayingAudio: true,
            isOnBattery: true,
            isLowPowerMode: true,
            isOwnWindowVisible: true
        )
        let decision = PerformanceGovernor.evaluateRules(conditions: conditions, settings: defaultSettings)
        #expect(decision.reason == "Window Covering")
        #expect(decision.shouldPause)
    }

    @Test func rulePriorityOwnWindowBeatsLowPowerBatteryAudio() {
        let conditions = GovernorConditions(
            isOtherAppPlayingAudio: true,
            isOnBattery: true,
            isLowPowerMode: true,
            isOwnWindowVisible: true
        )
        let decision = PerformanceGovernor.evaluateRules(conditions: conditions, settings: defaultSettings)
        #expect(decision.reason == "App Open")
        #expect(decision.shouldPause)
    }

    @Test func rulePriorityLowPowerBeatsBatteryAndAudio() {
        let conditions = GovernorConditions(
            isOtherAppPlayingAudio: true,
            isOnBattery: true,
            isLowPowerMode: true
        )
        let decision = PerformanceGovernor.evaluateRules(conditions: conditions, settings: defaultSettings)
        #expect(decision.reason == "Low Power Mode")
        #expect(decision.shouldPause)
    }

    @Test func batteryThrottlesAndCombinesWithOtherAudioMute() {
        let conditions = GovernorConditions(
            isOtherAppPlayingAudio: true,
            isOnBattery: true
        )
        let decision = PerformanceGovernor.evaluateRules(conditions: conditions, settings: defaultSettings)
        #expect(decision.action == .throttle)
        #expect(decision.reason == "Battery")
        #expect(decision.effectiveFPS == 15)
        #expect(decision.shouldMute)
        #expect(!decision.shouldPause)
        #expect(decision.state == .throttled(fps: 15, reason: "Battery"))
    }

    @Test func otherAudioOnlyMutesWithoutLoweringFPS() {
        let conditions = GovernorConditions(isOtherAppPlayingAudio: true)
        let decision = PerformanceGovernor.evaluateRules(conditions: conditions, settings: defaultSettings)
        #expect(decision.action == .mute)
        #expect(decision.reason == "Other Audio")
        #expect(decision.effectiveFPS == 60)
        #expect(decision.shouldMute)
        #expect(!decision.shouldPause)
        #expect(decision.state == .muted(fps: 60, reason: "Other Audio"))
    }

    @Test func throttleRespectsLowerTargetFPS() {
        var settings = defaultSettings
        settings.targetFPS = 12
        settings.throttleFPS = 24
        let decision = PerformanceGovernor.evaluateRules(
            conditions: GovernorConditions(isOnBattery: true),
            settings: settings
        )
        #expect(decision.action == .throttle)
        #expect(decision.effectiveFPS == 12)
    }

    @Test func higherSeverityLaterRuleWinsWhenEarlierRuleIsMild() {
        var settings = defaultSettings
        settings.onScreenSleep = .continuePlaying
        settings.onFullscreenApp = .mute
        settings.onBatteryPower = .throttle
        settings.onLowPowerMode = .continuePlaying

        let conditions = GovernorConditions(
            isScreenSleeping: true,
            hasFullscreenApp: true,
            isOnBattery: true,
            isLowPowerMode: true
        )
        let decision = PerformanceGovernor.evaluateRules(conditions: conditions, settings: settings)
        #expect(decision.action == .throttle)
        #expect(decision.reason == "Battery")
        #expect(decision.shouldMute)
        #expect(!decision.shouldPause)
    }
}
