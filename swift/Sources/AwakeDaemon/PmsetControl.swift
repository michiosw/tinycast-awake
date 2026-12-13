import Foundation

enum PmsetError: Error, LocalizedError {
    case helperNotInstalled
    case userCanceled
    case failed(String)

    var code: String {
        switch self {
        case .helperNotInstalled: "helper_not_installed"
        case .userCanceled: "user_canceled"
        case .failed: "pmset_failed"
        }
    }

    var errorDescription: String? {
        switch self {
        case .helperNotInstalled: "On+ requires one-time admin approval to enable lid-closed sleep control."
        case .userCanceled: "Admin authorization canceled."
        case .failed(let detail): detail
        }
    }
}

enum PmsetControl {
    static let helperPath = "/Library/PrivilegedHelperTools/awake-pmset"
    static let sudoersPath = "/etc/sudoers.d/tinycast-awake"

    /// Fast, zero-subprocess check: root-owned executable helper plus sudoers rule.
    static func isHelperInstalled() -> Bool {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: helperPath),
              fm.fileExists(atPath: sudoersPath),
              let owner = (try? fm.attributesOfItem(atPath: helperPath))?[.ownerAccountID] as? NSNumber,
              owner.intValue == 0 else {
            return false
        }
        return true
    }

    static func setDisableSleep(_ disabled: Bool) throws {
        guard isHelperInstalled() else { throw PmsetError.helperNotInstalled }
        let result = runProcess("/usr/bin/sudo", arguments: ["-n", helperPath, disabled ? "on" : "off"])
        guard result.status == 0 else {
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw PmsetError.failed(detail.isEmpty ? "Failed to update sleep setting (exit \(result.status))." : detail)
        }
        guard IOPMRootDomain.isSleepDisabled() == disabled else {
            throw PmsetError.failed("macOS did not apply SleepDisabled=\(disabled ? 1 : 0).")
        }
    }

    /// Generates and installs the narrow root-owned helper and sudoers rule inside a root-owned temp dir.
    /// Installs no LaunchAgent or login item.
    static func installHelper() throws {
        let user = NSUserName()
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-")
        guard !user.isEmpty, user.unicodeScalars.allSatisfy(allowed.contains) else {
            throw PmsetError.failed("Unsupported macOS username: \(user).")
        }

        // All file creation happens inside a root-owned 0700 mktemp directory (no /tmp TOCTOU race).
        let command = """
        set -e
        tmp=$(/usr/bin/mktemp -d /tmp/awake-install.XXXXXX)
        trap '/bin/rm -rf "$tmp"' EXIT
        /bin/chmod 0700 "$tmp"
        /bin/cat > "$tmp/helper" <<'AWAKE_EOF'
        #!/bin/sh
        case "$1" in
          on)  exec /usr/bin/pmset -a disablesleep 1 ;;
          off) exec /usr/bin/pmset -a disablesleep 0 ;;
          *)   echo "usage: awake-pmset on|off" >&2; exit 64 ;;
        esac
        AWAKE_EOF
        /bin/cat > "$tmp/sudoers" <<'AWAKE_EOF'
        # Allow Awake to toggle lid-closed sleep only via its fixed helper.
        \(user) ALL=(root) NOPASSWD: \(helperPath) on, \(helperPath) off
        AWAKE_EOF
        /bin/mkdir -p /Library/PrivilegedHelperTools /etc/sudoers.d
        /usr/sbin/chown root:wheel /Library/PrivilegedHelperTools /etc/sudoers.d
        /bin/chmod 0755 /Library/PrivilegedHelperTools /etc/sudoers.d
        /usr/bin/install -o root -g wheel -m 0755 "$tmp/helper" \(helperPath)
        /usr/sbin/visudo -cf "$tmp/sudoers"
        /usr/bin/install -o root -g wheel -m 0440 "$tmp/sudoers" \(sudoersPath)
        """

        try runPrivileged(command, prompt: "Awake needs one-time admin approval to enable closed-lid (On+) mode.")
        guard isHelperInstalled(),
              runProcess("/usr/bin/sudo", arguments: ["-n", "-l", helperPath, "on"], timeout: 3).status == 0 else {
            throw PmsetError.failed("Helper installed, but passwordless verification failed.")
        }
    }

    static func uninstallHelper() throws {
        try runPrivileged(
            "/bin/rm -f \(sudoersPath) \(helperPath)",
            prompt: "Awake needs admin approval to remove the closed-lid (On+) helper."
        )
    }

    private static func runPrivileged(_ shellCommand: String, prompt: String) throws {
        let escapedCommand = escapeAppleScript(shellCommand)
        let escapedPrompt = escapeAppleScript(prompt)
        let script = "do shell script \"\(escapedCommand)\" with administrator privileges with prompt \"\(escapedPrompt)\""
        let result = runProcess("/usr/bin/osascript", arguments: ["-e", script], timeout: 120)
        guard result.status == 0 else {
            let error = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if error.localizedCaseInsensitiveContains("User canceled") || error.contains("-128") {
                throw PmsetError.userCanceled
            }
            throw PmsetError.failed(error.isEmpty ? "Admin command failed (exit \(result.status))." : error)
        }
    }

    private static func escapeAppleScript(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
    }
}
