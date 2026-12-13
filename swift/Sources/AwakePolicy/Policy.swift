import Foundation

public enum AwakeMode: String, Codable, Sendable, Equatable {
    case off
    case on
    case onPlus = "on-plus"
}

public enum SessionPhase: String, Codable, Sendable, Equatable {
    case inactive
    case active
    case pausedBattery = "paused-battery"
    case pausedThermal = "paused-thermal"
}

public enum SessionKind: String, Codable, Sendable, Equatable {
    case indefinite
    case duration
    case until
    case app
}

public struct SessionSpec: Codable, Sendable, Equatable {
    public var mode: AwakeMode
    public var kind: SessionKind
    public var durationSeconds: Int?
    public var endsAtEpoch: Double?
    public var watchPid: Int32?
    public var watchAppName: String?
    public var batteryFloor: Int
    public var thermalGuard: Bool

    public init(
        mode: AwakeMode = .off,
        kind: SessionKind = .indefinite,
        durationSeconds: Int? = nil,
        endsAtEpoch: Double? = nil,
        watchPid: Int32? = nil,
        watchAppName: String? = nil,
        batteryFloor: Int = 20,
        thermalGuard: Bool = true
    ) {
        self.mode = mode
        self.kind = kind
        self.durationSeconds = durationSeconds
        self.endsAtEpoch = endsAtEpoch
        self.watchPid = watchPid
        self.watchAppName = watchAppName
        self.batteryFloor = max(0, min(95, batteryFloor))
        self.thermalGuard = thermalGuard
    }

    public func normalized() -> SessionSpec {
        var copy = self
        copy.batteryFloor = max(0, min(95, batteryFloor))
        return copy
    }
}

public struct BatterySnapshot: Codable, Sendable, Equatable {
    public let hasBattery: Bool
    public let percentage: Int?
    public let onACPower: Bool
    public let isCharging: Bool

    public init(hasBattery: Bool, percentage: Int?, onACPower: Bool, isCharging: Bool) {
        self.hasBattery = hasBattery
        self.percentage = percentage
        self.onACPower = onACPower
        self.isCharging = isCharging
    }
}

public struct PersistedState: Codable, Sendable, Equatable {
    public static let currentVersion = 2

    public var version = Self.currentVersion
    public var daemonPid: Int32?
    public var daemonStartedAt: Double?
    public var completedRequestID: String?
    public var phase: SessionPhase = .inactive
    public var session = SessionSpec()
    public var ownsDisableSleep = false
    public var savedBrightness: Float?
    public var lastError: String?
    public var lastErrorCode: String?

    public init(
        session: SessionSpec = SessionSpec(),
        savedBrightness: Float? = nil,
        lastError: String? = nil,
        lastErrorCode: String? = nil
    ) {
        self.session = session
        self.savedBrightness = savedBrightness
        self.lastError = lastError
        self.lastErrorCode = lastErrorCode
    }

    public static func inactive(
        from previous: PersistedState? = nil,
        savedBrightness: Float? = nil,
        error: String? = nil,
        errorCode: String? = nil
    ) -> PersistedState {
        var result = PersistedState(
            session: SessionSpec(
                batteryFloor: previous?.session.batteryFloor ?? 20,
                thermalGuard: previous?.session.thermalGuard ?? true
            ),
            savedBrightness: savedBrightness,
            lastError: error,
            lastErrorCode: errorCode
        )
        result.ownsDisableSleep = previous?.ownsDisableSleep ?? false
        return result
    }
}

public struct PowerPlan: Sendable, Equatable {
    public let phase: SessionPhase
    public let preventDisplaySleep: Bool
    public let preventSystemSleep: Bool
    public let disableLidSleep: Bool
    public let darkenBuiltInDisplay: Bool
}

public enum PowerPolicy {
    public static func plan(
        mode: AwakeMode,
        currentPhase: SessionPhase,
        battery: BatterySnapshot,
        batteryFloor: Int,
        thermalCritical: Bool,
        thermalGuard: Bool,
        lidClosed: Bool,
        externalDisplayConnected: Bool
    ) -> PowerPlan {
        let phase: SessionPhase
        if mode == .off {
            phase = .inactive
        } else if thermalGuard && mode == .onPlus && lidClosed && thermalCritical {
            phase = .pausedThermal
        } else if batteryFloor > 0,
                  battery.hasBattery,
                  !battery.onACPower,
                  !battery.isCharging,
                  let pct = battery.percentage,
                  pct <= batteryFloor || (currentPhase == .pausedBattery && pct < batteryFloor + 2) {
            phase = .pausedBattery
        } else if currentPhase == .pausedThermal && thermalCritical && lidClosed {
            phase = .pausedThermal
        } else {
            phase = .active
        }

        let active = phase == .active
        return PowerPlan(
            phase: phase,
            preventDisplaySleep: active && (mode == .on || (mode == .onPlus && !lidClosed)),
            preventSystemSleep: active && mode != .off,
            disableLidSleep: active && mode == .onPlus,
            darkenBuiltInDisplay: active && mode == .onPlus && lidClosed && !externalDisplayConnected
        )
    }
}
