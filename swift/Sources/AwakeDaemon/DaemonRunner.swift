import AwakePolicy
import CoreGraphics
import Darwin
import Foundation
import IOKit
import IOKit.ps

struct StateStore: Sendable {
    let directory: URL
    var stateURL: URL { directory.appendingPathComponent("state.json") }
    var desiredURL: URL { directory.appendingPathComponent("desired.json") }
    var lockURL: URL { directory.appendingPathComponent("daemon.lock") }
    var commandURL: URL { directory.appendingPathComponent("command.lock") }

    func ensureDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func read<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    func readState() throws -> PersistedState {
        do {
            let state = try JSONDecoder().decode(PersistedState.self, from: Data(contentsOf: stateURL))
            guard state.version == PersistedState.currentVersion else { throw ControlError.invalidState }
            return state
        } catch CocoaError.fileReadNoSuchFile {
            return .inactive()
        } catch {
            throw ControlError.invalidState
        }
    }

    func writeState(_ state: PersistedState) throws {
        try write(state, to: stateURL)
    }

    func write<T: Encodable>(_ value: T, to destination: URL) throws {
        try JSONEncoder().encode(value).write(to: destination, options: .atomic)
    }
}

@MainActor
final class DaemonRunner {
    private let store: StateStore
    private let executablePath: String
    private let assertions = PowerAssertions()
    private let display: DisplayController

    private var state: PersistedState
    private var lastPersisted: PersistedState?
    private let lock: FileLock
    private var requestID: String?
    private var requests: DispatchSourceFileSystemObject?
    private var darkenedWhileClosed = false

    private var signalSources: [DispatchSourceSignal] = []
    private var endTimer: DispatchSourceTimer?
    private var watchdogTimer: DispatchSourceTimer?
    private var processExitSource: DispatchSourceProcess?
    private var thermalObserver: NSObjectProtocol?
    private var ioNotifyPort: IONotificationPortRef?
    private var lidNotifier: io_object_t = 0
    private var batterySource: CFRunLoopSource?

    private static var active: DaemonRunner?

    init(store: StateStore, executablePath: String) throws {
        self.store = store
        self.executablePath = executablePath
        guard let lock = try FileLock(store.lockURL) else { throw ControlError.busy }
        self.lock = lock
        let previous = try store.readState()
        self.display = DisplayController(initialSavedBrightness: previous.savedBrightness)
        self.state = .inactive(from: previous, savedBrightness: previous.savedBrightness)
    }

    func run() -> Never {
        _ = setsid()
        let devNull = open("/dev/null", O_RDWR)
        if devNull >= 0 {
            _ = dup2(devNull, STDIN_FILENO)
            _ = dup2(devNull, STDOUT_FILENO)
            _ = dup2(devNull, STDERR_FILENO)
            if devNull > STDERR_FILENO { close(devNull) }
        }

        DaemonRunner.active = self
        let directory = open(store.directory.path, O_EVTONLY | O_CLOEXEC)
        guard directory >= 0 else { exit(1) }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: directory, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in self?.reloadDesired() }
        source.setCancelHandler { close(directory) }
        source.resume()
        requests = source
        installEventSources()
        reloadDesired()
        guard requestID != nil else { exit(1) }
        CFRunLoopRun()
        shutdown(sleepIfLidClosed: false)
    }

    private func installEventSources() {
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                self?.shutdown(sleepIfLidClosed: false)
            }
            source.resume()
            signalSources.append(source)
        }

        let rootDomain = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        if rootDomain != 0 {
            if let port = IONotificationPortCreate(kIOMainPortDefault) {
                ioNotifyPort = port
                CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port).takeUnretainedValue(), .defaultMode)
                let lidCallback: IOServiceInterestCallback = { _, _, _, _ in
                    DispatchQueue.main.async { DaemonRunner.active?.reconcile() }
                }
                _ = IOServiceAddInterestNotification(port, rootDomain, kIOGeneralInterest, lidCallback, nil, &lidNotifier)
            }
            IOObjectRelease(rootDomain)
        }

        let batteryCallback: IOPowerSourceCallbackType = { _ in
            DispatchQueue.main.async { DaemonRunner.active?.reconcile() }
        }
        if let source = IOPSNotificationCreateRunLoopSource(batteryCallback, nil)?.takeRetainedValue() {
            batterySource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        }

        let displayCallback: CGDisplayReconfigurationCallBack = { _, _, _ in
            DispatchQueue.main.async { DaemonRunner.active?.reconcile() }
        }
        _ = CGDisplayRegisterReconfigurationCallback(displayCallback, nil)

        thermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated { DaemonRunner.active?.reconcile() }
        }

        let watchdog = DispatchSource.makeTimerSource(queue: .main)
        watchdog.schedule(deadline: .now() + .seconds(30), repeating: .seconds(30), leeway: .seconds(2))
        watchdog.setEventHandler { [weak self] in
            guard let self else { return }
            if !FileManager.default.fileExists(atPath: self.executablePath) {
                self.shutdown(sleepIfLidClosed: false)
            }
            self.reconcile()
        }
        watchdog.resume()
        watchdogTimer = watchdog
    }

    private func reloadDesired() {
        guard let request = store.read(SessionRequest.self, from: store.desiredURL), request.id != requestID else { return }
        requestID = request.id
        state.completedRequestID = nil
        if request.session.mode == .off { shutdown(sleepIfLidClosed: false) }
        applySession(request.session)
    }

    private func applySession(_ desired: SessionSpec) {
        let now = Date().timeIntervalSince1970
        do { try desired.validate(now: now) }
        catch { shutdown(sleepIfLidClosed: false, failure: error) }
        let myPid = getpid()
        state.daemonPid = myPid
        state.daemonStartedAt = ProcessInspect.startTime(myPid)
        guard state.daemonStartedAt != nil else { shutdown(sleepIfLidClosed: false, failure: ControlError.incompatible) }
        state.session = desired.normalized()
        state.lastError = nil
        state.lastErrorCode = nil
        if state.session.mode != .onPlus { darkenedWhileClosed = false }

        endTimer?.cancel()
        endTimer = nil
        if let endsAt = state.session.endsAtEpoch {
            let timer = DispatchSource.makeTimerSource(queue: .main)
            timer.schedule(wallDeadline: .now() + (endsAt - now), leeway: .milliseconds(250))
            timer.setEventHandler { [weak self] in self?.shutdown(sleepIfLidClosed: true) }
            timer.resume()
            endTimer = timer
        }

        processExitSource?.cancel()
        processExitSource = nil
        if let watchPid = state.session.watchPid {
            if !ProcessInspect.isAlive(watchPid) { shutdown(sleepIfLidClosed: false, failure: ControlError.appExited) }
            let source = DispatchSource.makeProcessSource(identifier: watchPid, eventMask: .exit, queue: .main)
            source.setEventHandler { [weak self] in self?.shutdown(sleepIfLidClosed: true) }
            source.resume()
            processExitSource = source
        }

        reconcile()
    }

    private func reconcile() {
        let session = state.session
        if let endsAt = session.endsAtEpoch, Date().timeIntervalSince1970 >= endsAt { shutdown(sleepIfLidClosed: true) }
        if let watchPid = session.watchPid, !ProcessInspect.isAlive(watchPid) { shutdown(sleepIfLidClosed: true) }

        let lidClosed = IOPMRootDomain.isLidClosed()
        let externalDisplay = DisplayController.topology().hasExternal
        let previousPhase = state.phase
        let plan = PowerPolicy.plan(
            mode: session.mode,
            currentPhase: previousPhase,
            battery: BatteryReader.snapshot(),
            batteryFloor: session.batteryFloor,
            thermalCritical: ProcessInfo.processInfo.thermalState == .critical,
            thermalGuard: session.thermalGuard,
            lidClosed: lidClosed,
            externalDisplayConnected: externalDisplay
        )
        state.phase = plan.phase

        do {
            if !plan.darkenBuiltInDisplay {
                darkenedWhileClosed = false
                guard display.restoreBuiltIn(persist: { state.savedBrightness = $0 }) else { throw ControlError.brightness }
            }
            try state.syncSleep(required: plan.disableLidSleep, read: IOPMRootDomain.isSleepDisabled,
                                persist: store.writeState, set: PmsetControl.setDisableSleep)
            guard assertions.sync(
                preventDisplay: plan.preventDisplaySleep,
                preventSystem: plan.preventSystemSleep,
                reason: session.mode == .onPlus ? "Awake On+ (lid-closed)" : "Awake On"
            ) else { throw ControlError.assertion }
            if plan.darkenBuiltInDisplay && !darkenedWhileClosed {
                try display.darkenBuiltIn { saved in
                    state.savedBrightness = saved
                    try store.writeState(state)
                }
                darkenedWhileClosed = true
            }
            state.completedRequestID = requestID
            if state != lastPersisted {
                try store.writeState(state)
                lastPersisted = state
            }
        } catch {
            shutdown(sleepIfLidClosed: false, failure: error)
        }

        let justPaused = previousPhase == .active && (plan.phase == .pausedBattery || plan.phase == .pausedThermal)
        if justPaused && lidClosed && !externalDisplay { SystemSleepRequester.sleepNow() }
    }

    private func shutdown(sleepIfLidClosed: Bool, failure: Error? = nil) -> Never {
        let shouldSleep = sleepIfLidClosed && state.session.mode == .onPlus && IOPMRootDomain.isLidClosed()
            && !DisplayController.topology().hasExternal
        assertions.releaseAll()
        let finalState = store.restore(state, display: display, requestID: requestID, failure: failure)
        do { try store.writeState(finalState) } catch { exit(1) }
        if shouldSleep { SystemSleepRequester.sleepNow() }
        exit(finalState.lastError == nil ? 0 : 1)
    }
}

extension StateStore {
    @MainActor
    func restore(_ previous: PersistedState, display: DisplayController, requestID: String? = nil,
                 failure: Error? = nil) -> PersistedState {
        var state = previous
        var problem = failure
        if !display.restoreBuiltIn(persist: { state.savedBrightness = $0 }) { problem = ControlError.brightness }
        do {
            try state.syncSleep(required: false, read: IOPMRootDomain.isSleepDisabled,
                                persist: writeState, set: PmsetControl.setDisableSleep)
        } catch {
            problem = error
        }
        var result = PersistedState.inactive(from: state, savedBrightness: display.savedBrightness,
                                              error: problem?.localizedDescription, errorCode: problem?.awakeCode)
        result.completedRequestID = requestID
        return result
    }
}

extension Error {
    var awakeCode: String { (self as? PmsetError)?.code ?? (self as? ControlError)?.rawValue ?? "daemon_failed" }
}
