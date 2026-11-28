import Foundation
#if canImport(Darwin)
import Darwin
#endif
#if canImport(Metal)
import Metal
#endif

// MARK: - iPhone Hardware, Memory & Thermal Diagnostics (Section 15)

public struct DeviceMemorySnapshot: Sendable, Equatable {
    public let totalPhysicalRAMBytes: Int64
    public let procAvailableMemoryBytes: Int64
    public let appResidentMemoryBytes: Int64
    public let availableDiskBytes: Int64
    public let hasMetalGPU: Bool
    public let gpuName: String
    public let recommendedMaxWorkingSetBytes: Int64
    public let activeProcessorCount: Int
    public let thermalState: ProcessInfo.ThermalState

    /// Safe memory budget for loading model weights + KV cache without triggering iOS Jetsam.
    public var safeModelBudgetBytes: Int64 {
        // Reserve at least 450 MB headroom for SwiftUI, OS buffers, Metal command queues, and KV spikes
        let safetyHeadroom: Int64 = 450 * 1024 * 1024
        if procAvailableMemoryBytes > safetyHeadroom {
            return procAvailableMemoryBytes - safetyHeadroom
        }
        return max(512 * 1024 * 1024, Int64(Double(totalPhysicalRAMBytes) * 0.42))
    }
}

#if os(iOS)
@_silgen_name("os_proc_available_memory")
private func c_os_proc_available_memory() -> Int
#endif

public enum DeviceHardwareMonitor {

    public static func captureSnapshot() -> DeviceMemorySnapshot {
        let processInfo = ProcessInfo.processInfo
        let totalRAM = Int64(processInfo.physicalMemory)
        let residentRAM = currentResidentMemoryBytes()
        let procAvail = currentAvailableMemoryBytes(totalRAM: totalRAM, residentRAM: residentRAM)
        let freeDisk = availableDiskSpaceBytes()

        var hasMetal = false
        var gpuName = "CPU (ARM NEON / Accelerate)"
        var maxWorkingSet: Int64 = procAvail

        #if canImport(Metal)
        if let device = MTLCreateSystemDefaultDevice() {
            hasMetal = true
            gpuName = device.name
            if device.recommendedMaxWorkingSetSize > 0 {
                maxWorkingSet = Int64(device.recommendedMaxWorkingSetSize)
            }
        }
        #endif

        return DeviceMemorySnapshot(
            totalPhysicalRAMBytes: totalRAM,
            procAvailableMemoryBytes: procAvail,
            appResidentMemoryBytes: residentRAM,
            availableDiskBytes: freeDisk,
            hasMetalGPU: hasMetal,
            gpuName: gpuName,
            recommendedMaxWorkingSetBytes: maxWorkingSet,
            activeProcessorCount: max(2, processInfo.activeProcessorCount),
            thermalState: processInfo.thermalState
        )
    }

    public static func currentResidentMemoryBytes() -> Int64 {
        #if canImport(Darwin)
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let result: kern_return_t = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        if result == KERN_SUCCESS {
            return Int64(info.resident_size)
        }
        #endif
        return 0
    }

    public static func currentAvailableMemoryBytes(totalRAM: Int64, residentRAM: Int64) -> Int64 {
        #if os(iOS)
        let available = c_os_proc_available_memory()
        if available > 0 {
            return Int64(available)
        }
        #endif
        // Fallback on macOS / Simulator: conservative fraction of physical RAM minus current footprint
        return max(512 * 1024 * 1024, Int64(Double(totalRAM) * 0.65) - residentRAM)
    }

    public static func availableDiskSpaceBytes() -> Int64 {
        let homeURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        #if os(iOS)
        if let values = try? homeURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let capacity = values.volumeAvailableCapacityForImportantUsage {
            return capacity
        }
        #endif
        if let attrs = try? FileManager.default.attributesOfFileSystem(forPath: homeURL.path),
           let freeSize = attrs[.systemFreeSize] as? NSNumber {
            return freeSize.int64Value
        }
        return 0
    }

    /// Optimal CPU thread count balancing speed and thermal/battery efficiency on iPhone A-series chips.
    public static func optimalInferenceThreads() -> Int {
        let snapshot = captureSnapshot()
        let cores = snapshot.activeProcessorCount
        switch snapshot.thermalState {
        case .critical, .serious:
            return max(2, cores / 2)
        case .fair:
            return min(4, max(2, cores - 2))
        case .nominal:
            // On 6-core iPhones (2 performance + 4 efficiency), 4 threads avoids scheduler thrashing
            return min(6, max(2, cores - 2))
        @unknown default:
            return 4
        }
    }

    /// Evaluates whether a model can safely download and run on the user's iPhone.
    public static func assessCompatibility(
        for model: ModelDescriptor,
        isAlreadyDownloaded: Bool = false,
        currentlyLoadedModelBytes: Int64 = 0
    ) -> ModelCompatibilityVerdict {
        let snapshot = captureSnapshot()

        if !isAlreadyDownloaded {
            // Require file size + 300 MB safety buffer on disk
            let requiredDisk = model.fileSizeBytes + 300 * 1024 * 1024
            if snapshot.availableDiskBytes > 0 && snapshot.availableDiskBytes < requiredDisk {
                return .insufficientDiskSpace(
                    availableDisk: snapshot.availableDiskBytes,
                    requiredDisk: requiredDisk
                )
            }
        }

        // Reclaimable memory if an existing model will be unloaded before loading the new one
        let effectiveAvailable = snapshot.procAvailableMemoryBytes + currentlyLoadedModelBytes
        let hardLimit = max(effectiveAvailable, Int64(Double(snapshot.totalPhysicalRAMBytes) * 0.72))

        if model.minimumRAMBytes > hardLimit {
            return .incompatibleRAM(
                estimatedAvailableRAM: effectiveAvailable,
                requiredRAM: model.minimumRAMBytes
            )
        }

        if model.recommendedRAMBytes > effectiveAvailable {
            let formattedAvail = ByteCountFormatter.string(fromByteCount: effectiveAvailable, countStyle: .memory)
            return .tightMemoryWarning(
                estimatedAvailableRAM: effectiveAvailable,
                reason: "Доступно ~\(formattedAvail) ОЗУ. Рекомендуется уменьшить окно контекста до 2048 токенов и закрыть фоновые приложения."
            )
        }

        return .optimal(estimatedAvailableRAM: effectiveAvailable)
    }

    /// Dynamically adapts context window size so KV cache fits comfortably in remaining iPhone RAM.
    public static func recommendedContextLength(
        for model: ModelDescriptor,
        requestedContext: Int
    ) -> Int {
        let snapshot = captureSnapshot()
        let remainingAfterWeights = snapshot.procAvailableMemoryBytes - model.fileSizeBytes
        let clampedRequested = min(requestedContext, model.maxContextLength)

        if remainingAfterWeights < 450 * 1024 * 1024 {
            return min(clampedRequested, 1536)
        } else if remainingAfterWeights < 900 * 1024 * 1024 {
            return min(clampedRequested, 2048)
        } else if remainingAfterWeights < 1800 * 1024 * 1024 {
            return min(clampedRequested, 4096)
        }
        return clampedRequested
    }
}
