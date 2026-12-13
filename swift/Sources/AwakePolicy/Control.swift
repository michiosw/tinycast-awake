import Darwin
import Foundation

package struct SessionRequest: Codable, Sendable {
    package let id: String
    package let session: SessionSpec

    package init(session: SessionSpec) {
        id = UUID().uuidString
        self.session = session
    }

    package func completed(by state: PersistedState, idle: Bool, matches: (Int32, Double) -> Bool) -> Bool {
        guard state.completedRequestID == id else { return false }
        if state.lastError != nil { return idle }
        if session.mode == .off { return idle && !state.needsRecovery }
        return !idle && state.session == session && state.hasLiveOwner(matches: matches)
    }
}

package enum ControlError: String, LocalizedError {
    case busy, incompatible, invalidState, unknownPower, brightness, assertion, expired, appExited, timeout
    case invalidSession, stopRequired

    package var errorDescription: String? {
        switch self {
        case .invalidSession: "Invalid session specification."
        case .stopRequired: "Stop Awake before repairing power settings."
        case .busy: "Another Awake command is in progress. Try again."
        case .incompatible: "Cannot verify the running Awake daemon. Stop the previous version and try again."
        case .invalidState: "Cannot read Awake recovery data. The saved state was left untouched."
        case .unknownPower: "Cannot determine the current macOS sleep setting."
        case .brightness: "Could not restore display brightness. Awake will retry."
        case .assertion: "Could not apply macOS power assertions."
        case .expired: "End time must be in the future."
        case .appExited: "The selected application has quit."
        case .timeout: "Daemon did not acknowledge the request. Check Awake status."
        }
    }
}

extension SessionSpec {
    package func validate(now: Double) throws {
        guard mode != .off || kind == .indefinite else { throw ControlError.invalidSession }
        switch kind {
        case .until, .duration:
            guard let endsAtEpoch, endsAtEpoch.isFinite, watchPid == nil,
                  endsAtEpoch - now <= 365 * 86_400 else { throw ControlError.invalidSession }
            guard endsAtEpoch > now else { throw ControlError.expired }
        case .app:
            guard let watchPid, watchPid > 1, endsAtEpoch == nil else { throw ControlError.invalidSession }
        case .indefinite:
            guard endsAtEpoch == nil, watchPid == nil else { throw ControlError.invalidSession }
        }
    }
}

package final class FileLock {
    private let descriptor: Int32

    package init?(_ url: URL, wait: Duration = .zero) throws {
        let handle = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard handle >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let deadline = ContinuousClock.now + wait
        while flock(handle, LOCK_EX | LOCK_NB) != 0 {
            let failure = errno
            guard failure == EWOULDBLOCK, ContinuousClock.now < deadline else {
                close(handle)
                if failure == EWOULDBLOCK { return nil }
                throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
            }
            usleep(20_000)
        }
        descriptor = handle
    }

    deinit { close(descriptor) }
}

extension PersistedState {
    package var needsRecovery: Bool { session.mode != .off || ownsDisableSleep || savedBrightness != nil }

    package func hasLiveOwner(matches: (Int32, Double) -> Bool) -> Bool {
        guard session.mode != .off, completedRequestID != nil,
              let daemonPid, daemonPid > 1, let daemonStartedAt else { return false }
        return matches(daemonPid, daemonStartedAt)
    }

    package mutating func syncSleep(
        required: Bool, read: () -> Bool?, persist: (Self) throws -> Void, set: (Bool) throws -> Void
    ) throws {
        guard required || ownsDisableSleep else { return }
        guard let disabled = read() else { throw ControlError.unknownPower }
        if required {
            guard !disabled else { return }
            if !ownsDisableSleep {
                var intent = self
                intent.ownsDisableSleep = true
                try persist(intent)
                self = intent
            }
            try set(true)
        } else {
            if disabled { try set(false) }
            ownsDisableSleep = false
        }
    }
}
