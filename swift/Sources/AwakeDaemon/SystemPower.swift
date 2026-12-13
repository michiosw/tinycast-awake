import AppKit
import AwakePolicy
import CoreGraphics
import Darwin
import Foundation
import IOKit
import IOKit.ps
import IOKit.pwr_mgt

struct ProcessOutput: Sendable {
    let status: Int32
    let stdout: String
    let stderr: String
}

/// Runs a short-lived subprocess with non-polling timeout and SIGTERM -> SIGKILL escalation.
func runProcess(_ executable: String, arguments: [String], timeout: TimeInterval = 5) -> ProcessOutput {
    let task = Process()
    let outPipe = Pipe()
    let errPipe = Pipe()
    task.executableURL = URL(fileURLWithPath: executable)
    task.arguments = arguments
    task.standardInput = FileHandle.nullDevice
    task.standardOutput = outPipe
    task.standardError = errPipe

    let done = DispatchSemaphore(value: 0)
    task.terminationHandler = { _ in done.signal() }
    do {
        try task.run()
    } catch {
        return ProcessOutput(status: -1, stdout: "", stderr: error.localizedDescription)
    }

    if done.wait(timeout: .now() + timeout) == .timedOut {
        task.terminate()
        if done.wait(timeout: .now() + 0.5) == .timedOut {
            _ = Darwin.kill(task.processIdentifier, SIGKILL)
            _ = done.wait(timeout: .now() + 0.5)
        }
    }

    let stdout = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    let stderr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    return ProcessOutput(status: task.terminationStatus, stdout: stdout, stderr: stderr)
}

enum IOPMRootDomain {
    static func readBool(_ key: String) -> Bool? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        let prop = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        return (prop as? Bool) ?? (prop as? NSNumber)?.boolValue
    }

    static func isLidClosed() -> Bool { readBool("AppleClamshellState") ?? false }
    static func isSleepDisabled() -> Bool? { readBool("SleepDisabled") }
}

@MainActor
final class PowerAssertions {
    private var displayID: IOPMAssertionID?
    private var systemID: IOPMAssertionID?

    @discardableResult
    func sync(preventDisplay: Bool, preventSystem: Bool, reason: String) -> Bool {
        update(&displayID, active: preventDisplay, type: kIOPMAssertPreventUserIdleDisplaySleep as CFString, reason: reason)
        update(&systemID, active: preventSystem, type: kIOPMAssertPreventUserIdleSystemSleep as CFString, reason: reason)
        return (displayID != nil) == preventDisplay && (systemID != nil) == preventSystem
    }

    func releaseAll() {
        sync(preventDisplay: false, preventSystem: false, reason: "")
    }

    private func update(_ slot: inout IOPMAssertionID?, active: Bool, type: CFString, reason: String) {
        if active {
            guard slot == nil else { return }
            var id: IOPMAssertionID = 0
            if IOPMAssertionCreateWithName(type, IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &id) == kIOReturnSuccess {
                slot = id
            }
        } else if let id = slot {
            let status = IOPMAssertionRelease(id)
            if status == kIOReturnSuccess || status == kIOReturnBadArgument || status == kIOReturnNotPermitted {
                slot = nil
            }
        }
    }
}

@MainActor
final class DisplayController {
    private typealias GetFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetFn = @convention(c) (CGDirectDisplayID, Float) -> Int32

    private static let symbols: (get: GetFn?, set: SetFn?) = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY | RTLD_LOCAL) else {
            return (nil, nil)
        }
        return (
            dlsym(handle, "DisplayServicesGetBrightness").map { unsafeBitCast($0, to: GetFn.self) },
            dlsym(handle, "DisplayServicesSetBrightness").map { unsafeBitCast($0, to: SetFn.self) }
        )
    }()

    private var cachedBuiltInID: CGDirectDisplayID?
    private(set) var savedBrightness: Float?

    init(initialSavedBrightness: Float? = nil) {
        if let value = initialSavedBrightness, value.isFinite {
            savedBrightness = min(max(value, 0), 1)
        }
    }

    var isDimmed: Bool { savedBrightness != nil }

    static func topology() -> (builtIn: CGDirectDisplayID?, hasExternal: Bool) {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success else { return (nil, false) }
        let online = ids.prefix(Int(count))
        return (online.first { CGDisplayIsBuiltin($0) != 0 }, online.contains { CGDisplayIsBuiltin($0) == 0 })
    }

    private func builtInID() -> CGDirectDisplayID? {
        guard let id = Self.topology().builtIn ?? cachedBuiltInID else { return nil }
        cachedBuiltInID = id
        return id
    }

    func readBuiltInBrightness() -> Float? {
        guard let get = Self.symbols.get, let id = builtInID() else { return nil }
        var value: Float = 0
        return (get(id, &value) == 0 && value.isFinite) ? min(max(value, 0), 1) : nil
    }

    @discardableResult
    func writeBuiltInBrightness(_ value: Float) -> Bool {
        guard let set = Self.symbols.set, let id = builtInID() else { return false }
        return set(id, min(max(value, 0), 1)) == 0
    }

    func darkenBuiltIn(persist: (Float) throws -> Void) rethrows {
        if savedBrightness == nil, let current = readBuiltInBrightness(), current > 0.01 {
            try persist(current)
            savedBrightness = current
        }
        if savedBrightness != nil { _ = writeBuiltInBrightness(0) }
        _ = runProcess("/usr/bin/pmset", arguments: ["displaysleepnow"])
    }

    @discardableResult
    func restoreBuiltIn(persist: (Float?) -> Void) -> Bool {
        guard let target = savedBrightness else { return true }
        guard writeBuiltInBrightness(target) else { return false }
        savedBrightness = nil
        persist(nil)
        return true
    }

    func forceRestore(persist: (Float?) -> Void) -> Bool {
        if savedBrightness != nil { return restoreBuiltIn(persist: persist) }
        if let current = readBuiltInBrightness(), current < 0.05 { return writeBuiltInBrightness(0.65) }
        return true
    }
}

enum BatteryReader {
    static func snapshot() -> BatterySnapshot {
        let desktop = BatterySnapshot(hasBattery: false, percentage: nil, onACPower: true, isCharging: false)
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else {
            return desktop
        }
        for source in sources {
            guard let desc = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any] else { continue }
            let type = desc[kIOPSTypeKey as String] as? String
            guard type == nil || type == kIOPSInternalBatteryType as String else { continue }
            let current = desc[kIOPSCurrentCapacityKey as String] as? Int
            let maxCap = desc[kIOPSMaxCapacityKey as String] as? Int
            let percentage: Int? = if let current, let maxCap, maxCap > 0 {
                Int((Double(current) / Double(maxCap) * 100).rounded())
            } else {
                current
            }
            return BatterySnapshot(
                hasBattery: true,
                percentage: percentage,
                onACPower: (desc[kIOPSPowerSourceStateKey as String] as? String) == kIOPSACPowerValue as String,
                isCharging: (desc[kIOPSIsChargingKey as String] as? Bool) ?? false
            )
        }
        return desktop
    }
}

enum SystemSleepRequester {
    @discardableResult
    static func sleepNow() -> Bool {
        let connection = IOPMFindPowerManagement(kIOMainPortDefault)
        guard connection != 0 else { return false }
        defer { IOServiceClose(connection) }
        return IOPMSleepSystem(connection) == kIOReturnSuccess
    }
}

struct RunningAppInfo: Codable, Sendable {
    let pid: Int32
    let name: String
    let bundlePath: String?
}

enum RunningAppsReader {
    static func list() -> [RunningAppInfo] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && !$0.isTerminated }
            .compactMap { app in
                guard let name = app.localizedName ?? app.bundleURL?.deletingPathExtension().lastPathComponent, !name.isEmpty else {
                    return nil
                }
                return RunningAppInfo(pid: app.processIdentifier, name: name, bundlePath: app.bundleURL?.path)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

enum ProcessInspect {
    static func isAlive(_ pid: Int32) -> Bool {
        pid > 1 && (Darwin.kill(pid, 0) == 0 || errno == EPERM)
    }

    static func startTime(_ pid: Int32) -> Double? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return Double(info.kp_proc.p_starttime.tv_sec) + Double(info.kp_proc.p_starttime.tv_usec) / 1_000_000
    }

    static func matches(pid: Int32, expectedStart: Double?) -> Bool {
        guard isAlive(pid) else { return false }
        guard let expectedStart else { return false }
        return startTime(pid) == expectedStart
    }
}
