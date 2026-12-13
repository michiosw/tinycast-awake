# On+ setup and removal

Use **On** if you only need to prevent idle sleep. It needs no admin approval and lets your Mac sleep when you close the lid.

To keep working with the lid closed, choose **On+** in Awake and approve the macOS prompt once. Awake darkens the built-in display when you close the lid and restores brightness when you open it.

**Keep your Mac on a hard, ventilated surface, never in a bag.** By default, Awake pauses at 20% battery or lower when unplugged. On+ also pauses at critical thermal pressure with the lid closed.

## What you approve

- `/Library/PrivilegedHelperTools/awake-pmset` is a root-owned script (`root:wheel`, `0755`). It accepts only `on` or `off` to change the system-wide `pmset -a disablesleep` setting.
- `/etc/sudoers.d/tinycast-awake` (`0440`) lets your account run those two commands without another password prompt. **Any process running as your user can invoke them**, not just Awake.

## Recovery and removal

Awake installs no LaunchAgent. After a crash or restart, open Awake to trigger a status check. It tries to restore saved brightness and clears `SleepDisabled` only if it recorded enabling it. Failed restores are retried on the next check. Keep the helper and Awake’s data until recovery succeeds.

If automatic recovery fails, stop the session and choose **Repair Sleep & Brightness**. This can override settings you had before starting Awake.

Before updating, stop the session in the old version. Before uninstalling, choose **Remove On+ Helper** in Awake’s actions and wait for cleanup to succeed.
