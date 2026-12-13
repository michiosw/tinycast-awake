import AwakePolicy
import Foundation

nonisolated(unsafe) private var passed = 0
nonisolated(unsafe) private var failed = 0

private func check(_ condition: Bool, _ label: String, file: StaticString = #file, line: UInt = #line) {
    if condition {
        passed += 1
    } else {
        failed += 1
        fputs("FAIL [\(file):\(line)] \(label)\n", stderr)
    }
}

private func suite(_ name: String, _ body: () -> Void) {
    let failuresBefore = failed
    body()
    print("[\(failed == failuresBefore ? "PASS" : "FAIL")] \(name)")
}

private func planFor(
    mode: AwakeMode = .onPlus,
    currentPhase: SessionPhase = .active,
    battery: BatterySnapshot = BatterySnapshot(hasBattery: true, percentage: 90, onACPower: true, isCharging: false),
    floor: Int = 20,
    thermalCritical: Bool = false,
    thermalGuard: Bool = true,
    lidClosed: Bool = false,
    externalDisplay: Bool = false
) -> PowerPlan {
    PowerPolicy.plan(
        mode: mode,
        currentPhase: currentPhase,
        battery: battery,
        batteryFloor: floor,
        thermalCritical: thermalCritical,
        thermalGuard: thermalGuard,
        lidClosed: lidClosed,
        externalDisplayConnected: externalDisplay
    )
}

suite("On keeps display and system awake while open, never disables lid sleep") {
    let open = planFor(mode: .on, lidClosed: false)
    check(open.preventDisplaySleep, "display awake when open")
    check(open.preventSystemSleep, "system awake")
    check(!open.disableLidSleep, "never disables lid sleep in On")

    let closed = planFor(mode: .on, lidClosed: true)
    check(!closed.darkenBuiltInDisplay, "never darkens built-in display in On")
}

suite("On+ keeps display on when open, darkens built-in panel when closed without external monitor") {
    let open = planFor(mode: .onPlus, lidClosed: false)
    check(open.preventDisplaySleep, "display awake when open")
    check(open.preventSystemSleep, "system awake when open")
    check(open.disableLidSleep, "disables lid sleep")
    check(!open.darkenBuiltInDisplay, "does not darken when open")

    let closedAlone = planFor(mode: .onPlus, lidClosed: true, externalDisplay: false)
    check(!closedAlone.preventDisplaySleep, "allows display sleep when closed")
    check(closedAlone.preventSystemSleep, "keeps system awake when closed")
    check(closedAlone.disableLidSleep, "keeps lid sleep disabled")
    check(closedAlone.darkenBuiltInDisplay, "darkens built-in display when closed alone")

    let closedExternal = planFor(mode: .onPlus, lidClosed: true, externalDisplay: true)
    check(!closedExternal.darkenBuiltInDisplay, "does not darken when external monitor is attached")
}

suite("Battery guard pauses at floor on battery, applies hysteresis, resumes on AC") {
    let low = BatterySnapshot(hasBattery: true, percentage: 20, onACPower: false, isCharging: false)
    let paused = planFor(battery: low, lidClosed: true)
    check(paused.phase == .pausedBattery, "pauses at 20% on battery")
    check(!paused.disableLidSleep, "releases disablesleep while paused")
    check(!paused.preventSystemSleep, "releases system assertion while paused")

    let bounce = BatterySnapshot(hasBattery: true, percentage: 21, onACPower: false, isCharging: false)
    let stillPaused = planFor(currentPhase: .pausedBattery, battery: bounce, lidClosed: true)
    check(stillPaused.phase == .pausedBattery, "hysteresis stays paused at 21%")

    let plugged = BatterySnapshot(hasBattery: true, percentage: 19, onACPower: true, isCharging: true)
    let resumed = planFor(currentPhase: .pausedBattery, battery: plugged, lidClosed: true)
    check(resumed.phase == .active, "resumes immediately on AC")
}

suite("Thermal guard pauses On+ only when critical with lid closed") {
    let paused = planFor(mode: .onPlus, thermalCritical: true, lidClosed: true)
    check(paused.phase == .pausedThermal, "pauses On+ when critical and closed")

    let openOn = planFor(mode: .on, thermalCritical: true, lidClosed: false)
    check(openOn.phase == .active, "does not pause lid-open On mode")
}

suite("PersistedState preserves saved brightness and clamps battery floor") {
    let previous = PersistedState(
        session: SessionSpec(mode: .onPlus, batteryFloor: 150),
        savedBrightness: 0.48
    )
    check(previous.session.batteryFloor == 95, "clamps battery floor to 95")
    let fallback = PersistedState.inactive(from: previous, savedBrightness: previous.savedBrightness)
    check(fallback.savedBrightness == 0.48, "preserves saved brightness when restore fails")
    check(fallback.version == PersistedState.currentVersion, "writes current schema version")
}

suite("Sleep ownership and recovery") {
    var state = PersistedState.inactive()
    var events: [String] = []
    do {
        try state.syncSleep(required: true, read: { true }, persist: { _ in events.append("persist") }, set: { _ in events.append("set") })
        check(!state.ownsDisableSleep && events.isEmpty, "Do not claim an existing setting")
        do {
            try state.syncSleep(required: true, read: { nil }, persist: { _ in }, set: { _ in events.append("set") })
            check(false, "Reject unreadable settings")
        } catch ControlError.unknownPower {
            check(events.isEmpty, "Unknown settings stay untouched")
        }
        do {
            try state.syncSleep(required: true, read: { false }, persist: { _ in throw ControlError.invalidState }, set: { _ in events.append("set") })
            check(false, "Propagate persistence failures")
        } catch ControlError.invalidState {
            check(events.isEmpty, "Never enable before persisting ownership")
        }
        state = .inactive()
        try state.syncSleep(required: true, read: { false }, persist: { intent in
            if intent.ownsDisableSleep { events.append("persist") }
        }, set: { enabled in events.append(enabled ? "enable" : "disable") })
        check(events == ["persist", "enable"], "Record intent before enabling")
        do {
            try state.syncSleep(required: false, read: { true }, persist: { _ in }, set: { _ in throw ControlError.unknownPower })
            check(false, "Propagate cleanup failures")
        } catch ControlError.unknownPower {
            state = .inactive(from: state)
            check(state.ownsDisableSleep && state.needsRecovery, "Failed cleanup stays recoverable after shutdown")
        }
        try state.syncSleep(required: false, read: { true }, persist: { _ in }, set: { enabled in events.append(enabled ? "enable" : "disable") })
        check(!state.needsRecovery && events.last == "disable", "Retry clears ownership on success")
    } catch { check(false, "Unexpected sleep error: \(error)") }
}

suite("Request acknowledgement and process identity") {
    let session = SessionSpec(mode: .on)
    let request = SessionRequest(session: session)
    var state = PersistedState(session: session)
    state.daemonPid = 42
    state.daemonStartedAt = 123
    state.phase = .active
    func matches(_ pid: Int32, _ start: Double) -> Bool { pid == 42 && start == 123 }
    check(!request.completed(by: state, idle: false, matches: matches), "Pending application is not success")
    state.completedRequestID = SessionRequest(session: session).id
    check(!request.completed(by: state, idle: false, matches: matches), "An earlier identical request cannot acknowledge this one")
    state.completedRequestID = request.id
    check(request.completed(by: state, idle: false, matches: matches), "Matching live daemon acknowledged this request")
    check(!request.completed(by: state, idle: true, matches: matches), "An unlocked daemon is not live")
    state.daemonStartedAt = 122
    check(!request.completed(by: state, idle: false, matches: matches), "PID reuse invalidates the response")
    state.daemonStartedAt = nil
    check(!state.hasLiveOwner(matches: matches), "Missing process identity fails closed")
}

suite("Command serialization") {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("command.lock")
        try withExtendedLifetime(try FileLock(url)) { lock in
            check(lock != nil, "First command takes the lock")
            let contender = try FileLock(url, wait: .milliseconds(10))
            check(contender == nil, "Concurrent command cannot enter")
        }
        let next = try FileLock(url)
        check(next != nil, "Next command takes the released lock")
    } catch { check(false, "Unexpected locking error: \(error)") }
}

suite("Session validation") {
    func accepts(_ session: SessionSpec) -> Bool { (try? session.validate(now: 100)) != nil }
    check(accepts(SessionSpec(mode: .on, kind: .duration, endsAtEpoch: 101)), "Future deadline accepted")
    check(!accepts(SessionSpec(mode: .on, kind: .until, endsAtEpoch: 100)), "Elapsed deadline rejected")
    check(!accepts(SessionSpec(mode: .on, kind: .duration)), "Missing deadline cannot become indefinite")
    check(!accepts(SessionSpec(mode: .on, kind: .until, endsAtEpoch: 1e20)), "Out-of-range deadline rejected")
    check(!accepts(SessionSpec(mode: .on, kind: .app, watchPid: 1)), "System PID rejected")
    check(!accepts(SessionSpec(mode: .on, kind: .app)), "Missing watched PID rejected")
    check(!accepts(SessionSpec(mode: .on, kind: .indefinite, endsAtEpoch: 110)), "Contradictory kind rejected")
    check(accepts(SessionSpec(mode: .on, kind: .app, watchPid: 42)), "App session accepted")
}

print("Swift policy tests: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
