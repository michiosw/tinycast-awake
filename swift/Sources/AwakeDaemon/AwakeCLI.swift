import AppKit
import AwakePolicy
import Darwin
import Foundation

struct StatusResponse: Codable, Sendable {
    let session: SessionSpec
    let phase: SessionPhase
    let remainingSeconds: Int?
    let batteryPercentage: Int?
    let onACPower: Bool
    let orphanedDisableSleep: Bool
    let onPlusHelperInstalled: Bool
    let reduceMotion: Bool
    let error: String?
    let errorCode: String?
}

private func writeJSON<T: Encodable>(_ value: T) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    if let data = try? encoder.encode(value) {
        FileHandle.standardOutput.write(data + Data("\n".utf8))
    }
}

private func matchesOwner(_ pid: Int32, _ start: Double) -> Bool {
    ProcessInspect.matches(pid: pid, expectedStart: start)
}

@MainActor
private func status(_ state: PersistedState, failure: Error? = nil) -> StatusResponse {
    let battery = BatteryReader.snapshot()
    let remaining = state.session.endsAtEpoch.flatMap { Int(exactly: max(0, ceil($0 - Date().timeIntervalSince1970))) }
    let orphaned = IOPMRootDomain.isSleepDisabled() == true && (state.session.mode != .onPlus || state.phase != .active)
    return StatusResponse(
        session: state.session,
        phase: state.phase,
        remainingSeconds: remaining,
        batteryPercentage: battery.hasBattery ? battery.percentage : nil,
        onACPower: battery.onACPower,
        orphanedDisableSleep: orphaned,
        onPlusHelperInstalled: PmsetControl.isHelperInstalled(),
        reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
        error: failure?.localizedDescription ?? state.lastError,
        errorCode: failure?.awakeCode ?? state.lastErrorCode
    )
}

@MainActor
private struct Controller {
    let store: StateStore
    let executablePath: String

    func snapshot(repair: Bool = false, clearError: Bool = false) throws -> PersistedState {
        guard let idle = try FileLock(store.lockURL) else {
            let state = try store.readState()
            guard state.hasLiveOwner(matches: matchesOwner) else { throw ControlError.incompatible }
            guard !repair else { throw ControlError.stopRequired }
            return state
        }
        defer { withExtendedLifetime(idle) {} }
        let state = try store.readState()
        guard state.needsRecovery || repair || (clearError && state.lastError != nil) else { return state }
        let display = DisplayController(initialSavedBrightness: state.savedBrightness)
        let restored = store.restore(state, display: display)
        try store.writeState(restored)
        if repair && restored.lastError == nil {
            if !state.ownsDisableSleep {
                guard let disabled = IOPMRootDomain.isSleepDisabled() else { throw ControlError.unknownPower }
                if disabled { try PmsetControl.setDisableSleep(false) }
            }
            if state.savedBrightness == nil && !display.forceRestore(persist: { _ in }) { throw ControlError.brightness }
        }
        return restored
    }

    func submit(_ session: SessionSpec) throws -> PersistedState {
        try session.validate(now: Date().timeIntervalSince1970)
        if session.mode == .onPlus && !PmsetControl.isHelperInstalled() { throw PmsetError.helperNotInstalled }
        let current = try snapshot(clearError: session.mode == .off)
        if current.session.mode == .off && (current.needsRecovery || session.mode == .off) { return current }
        let request = SessionRequest(session: session)
        try store.write(request, to: store.desiredURL)
        if current.session.mode == .off {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: executablePath)
            task.arguments = ["run", "--state-dir", store.directory.path]
            task.standardInput = FileHandle.nullDevice
            task.standardOutput = FileHandle.nullDevice
            task.standardError = FileHandle.nullDevice
            try task.run()
        }
        let deadline = ContinuousClock.now + .seconds(6)
        repeat {
            let state = try store.readState()
            if state.completedRequestID == request.id {
                let idle = try FileLock(store.lockURL)
                if request.completed(by: state, idle: idle != nil, matches: matchesOwner) { return state }
            }
            usleep(20_000)
        } while ContinuousClock.now < deadline
        throw ControlError.timeout
    }

    func perform(_ command: String, payload: String) throws -> PersistedState {
        guard let lock = try FileLock(store.commandURL, wait: command == "status" ? .zero : .seconds(2)) else {
            throw ControlError.busy
        }
        defer { withExtendedLifetime(lock) {} }
        switch command {
        case "status": return try snapshot()
        case "apply":
            guard let spec = try? JSONDecoder().decode(SessionSpec.self, from: Data(payload.utf8)) else {
                throw ControlError.invalidSession
            }
            return try submit(spec.normalized())
        case "stop": return try submit(SessionSpec())
        case "repair": return try snapshot(repair: true)
        case "install-on-plus":
            try PmsetControl.installHelper()
            return try snapshot(clearError: true)
        case "uninstall-on-plus":
            let stopped = try submit(SessionSpec())
            guard stopped.lastError == nil && !stopped.needsRecovery else { return stopped }
            try PmsetControl.uninstallHelper()
            return stopped
        default: exit(64)
        }
    }
}

private func optionValue(_ flag: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

@main
struct AwakeDaemonCLI {
    @MainActor
    static func main() {
        let arguments = CommandLine.arguments
        let command = arguments.count > 1 ? arguments[1] : "status"
        let stateDirectory = optionValue("--state-dir", in: arguments).map {
            URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true)
        } ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            "Library/Application Support/tinycast-awake",
            isDirectory: true
        )
        let store = StateStore(directory: stateDirectory)
        let executablePath = URL(fileURLWithPath: arguments[0]).standardizedFileURL.path

        if command == "apps" {
            writeJSON(RunningAppsReader.list())
            return
        }
        do {
            try store.ensureDirectory()
            if command == "run" { try DaemonRunner(store: store, executablePath: executablePath).run() }
            let controller = Controller(store: store, executablePath: executablePath)
            let result = try controller.perform(command, payload: arguments.count > 2 ? arguments[2] : "")
            writeJSON(status(result))
        } catch {
            if command == "run" { exit(1) }
            let state = (try? store.readState()) ?? .inactive()
            let verified = state.hasLiveOwner(matches: matchesOwner)
            writeJSON(status(verified ? state : .inactive(from: state), failure: error))
        }
    }
}
