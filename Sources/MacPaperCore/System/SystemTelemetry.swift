import Darwin
import Foundation

public struct TelemetrySnapshot: Equatable, Sendable {
    public var chipName: String
    public var physicalMemoryGB: Double
    public var coreCount: Int
    /// Normalized total-chip CPU usage percentage (`singleCoreCPUPercent / coreCount`).
    public var processCPUUsagePercent: Double
    /// Unnormalized sum of live thread CPU percentages (100% == 1 full core).
    public var singleCoreCPUPercent: Double
    public var processMemoryMB: Double
    public var activeDisplayFPS: [String: Double]
    public var averageFPS: Double
    public var timestamp: Date

    /// Convenience alias for `processCPUUsagePercent` (normalized total-chip %).
    public var cpuUsagePercent: Double { processCPUUsagePercent }

    public init(
        chipName: String = SystemTelemetry.readChipName(),
        physicalMemoryGB: Double = SystemTelemetry.readPhysicalMemoryGB(),
        coreCount: Int = SystemTelemetry.readCoreCount(),
        processCPUUsagePercent: Double = 0,
        singleCoreCPUPercent: Double? = nil,
        processMemoryMB: Double = 0,
        activeDisplayFPS: [String: Double] = [:],
        timestamp: Date = Date()
    ) {
        let safeCores = max(1, coreCount)
        self.chipName = chipName
        self.physicalMemoryGB = physicalMemoryGB
        self.coreCount = safeCores
        self.processCPUUsagePercent = processCPUUsagePercent
        self.singleCoreCPUPercent = singleCoreCPUPercent ?? (processCPUUsagePercent * Double(safeCores))
        self.processMemoryMB = processMemoryMB
        self.activeDisplayFPS = activeDisplayFPS
        if activeDisplayFPS.isEmpty {
            self.averageFPS = 0
        } else {
            self.averageFPS = activeDisplayFPS.values.reduce(0, +) / Double(activeDisplayFPS.count)
        }
        self.timestamp = timestamp
    }
}

public final class SystemTelemetry: @unchecked Sendable {
    public static let shared = SystemTelemetry()

    public let chipName: String
    public let physicalMemoryGB: Double
    public let coreCount: Int

    public init() {
        self.chipName = Self.readChipName()
        self.physicalMemoryGB = Self.readPhysicalMemoryGB()
        self.coreCount = Self.readCoreCount()
    }

    public func capture(displayFPS: [String: Double]) -> TelemetrySnapshot {
        let rawSingleCore = Self.readRawProcessCPUUsage()
        let normalized = rawSingleCore / Double(max(1, coreCount))
        return TelemetrySnapshot(
            chipName: chipName,
            physicalMemoryGB: physicalMemoryGB,
            coreCount: coreCount,
            processCPUUsagePercent: normalized,
            singleCoreCPUPercent: rawSingleCore,
            processMemoryMB: Self.readProcessMemoryMB(),
            activeDisplayFPS: displayFPS,
            timestamp: Date()
        )
    }

    public static func readChipName() -> String {
        var size: Int = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 0 else {
            return "Apple Silicon"
        }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0) == 0 else {
            return "Apple Silicon"
        }
        let name = String(cString: buffer).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Apple Silicon" : name
    }

    public static func readPhysicalMemoryGB() -> Double {
        Double(ProcessInfo.processInfo.physicalMemory) / (1024.0 * 1024.0 * 1024.0)
    }

    public static func readCoreCount() -> Int {
        max(1, ProcessInfo.processInfo.activeProcessorCount)
    }

    /// Reads process physical footprint (`TASK_VM_INFO.phys_footprint`) matching Activity Monitor.
    /// Falls back to `MACH_TASK_BASIC_INFO.resident_size` if unavailable.
    public static func readProcessMemoryMB() -> Double {
        var vmInfo = task_vm_info_data_t()
        var vmCount = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let vmResult = withUnsafeMutablePointer(to: &vmInfo) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &vmCount)
            }
        }
        if vmResult == KERN_SUCCESS {
            return Double(vmInfo.phys_footprint) / (1024.0 * 1024.0)
        }

        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Double(info.resident_size) / (1024.0 * 1024.0)
    }

    /// Normalized total-chip CPU usage percentage (`0...100%`).
    public static func readProcessCPUUsage() -> Double {
        readRawProcessCPUUsage() / Double(readCoreCount())
    }

    /// Unnormalized sum of live thread CPU usage (`100% == 1 full core`).
    /// Properly deallocates every Mach thread port send right to prevent kernel port leaks.
    public static func readRawProcessCPUUsage() -> Double {
        var threadList: thread_act_array_t?
        var threadCount: mach_msg_type_number_t = 0
        let kerr = task_threads(mach_task_self_, &threadList, &threadCount)
        guard kerr == KERN_SUCCESS, let threads = threadList else {
            return 0
        }
        defer {
            for index in 0..<Int(threadCount) {
                mach_port_deallocate(mach_task_self_, threads[index])
            }
            let size = vm_size_t(threadCount) * vm_size_t(MemoryLayout<thread_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: threads), size)
        }

        let expectedCount = mach_msg_type_number_t(
            MemoryLayout<thread_basic_info_data_t>.size / MemoryLayout<natural_t>.size
        )
        var totalCPU: Double = 0
        for index in 0..<Int(threadCount) {
            var basicInfo = thread_basic_info_data_t()
            var infoCount = expectedCount
            let res = withUnsafeMutablePointer(to: &basicInfo) { ptr in
                ptr.withMemoryRebound(to: integer_t.self, capacity: Int(expectedCount)) { rawPtr in
                    thread_info(
                        threads[index],
                        thread_flavor_t(THREAD_BASIC_INFO),
                        rawPtr,
                        &infoCount
                    )
                }
            }
            if res == KERN_SUCCESS, (basicInfo.flags & TH_FLAGS_IDLE) == 0 {
                totalCPU += Double(basicInfo.cpu_usage) / Double(TH_USAGE_SCALE) * 100.0
            }
        }
        return max(0, totalCPU)
    }
}
