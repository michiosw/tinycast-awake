import { confirmAlert, showHUD, showToast, Toast } from "@raycast/api";
import { applySession, getStatus, installOnPlus, readPreferences, stopSession } from "./daemon";
import { type AwakeStatus, buildExtendedSpec, buildSessionSpec, menuIcon, type SessionOverrides } from "./state";
import type { ActiveMode, AwakeMode } from "./time";

export interface EnsureHelperOptions {
  confirmBeforePrompt?: boolean;
  skipSync?: "menu-bar" | "toggle";
  onStatus?: (status: AwakeStatus) => void;
}

export async function ensureOnPlusReady(
  current: AwakeStatus | null,
  options: EnsureHelperOptions = {},
): Promise<boolean> {
  const latest = current ?? (await getStatus());
  if (latest.onPlusHelperInstalled) return true;

  if (options.confirmBeforePrompt) {
    const confirmed = await confirmAlert({
      title: "Enable On+ (Lid-Closed Mode)?",
      message: "One-time macOS admin approval installs a narrow helper to toggle lid-closed sleep. No login item is added.",
      primaryAction: { title: "Enable On+" },
    });
    if (!confirmed) return false;

    const toast = await showToast({ style: Toast.Style.Animated, title: "Waiting for macOS approval…" });
    const installed = await installOnPlus(options.skipSync);
    options.onStatus?.(installed);
    if (installed.error) {
      toast.style = Toast.Style.Failure;
      toast.title = installed.errorCode === "user_canceled" ? "Setup canceled" : "Setup failed";
      toast.message = installed.error;
      return false;
    }
    toast.style = Toast.Style.Success;
    toast.title = "On+ ready";
    return true;
  }

  const installed = await installOnPlus(options.skipSync);
  options.onStatus?.(installed);
  if (installed.error) {
    await showHUD(installed.errorCode === "user_canceled" ? "Setup canceled" : installed.error);
    return false;
  }
  return true;
}

export async function activateMode(
  current: AwakeStatus | null,
  target: AwakeMode,
  overrides: SessionOverrides = {},
  options: EnsureHelperOptions = {},
): Promise<AwakeStatus | null> {
  const sync = { skipSync: options.skipSync, previousIcon: current ? menuIcon(current) : undefined };
  if (target === "off") return stopSession(sync);
  if (target === "on-plus" && !(await ensureOnPlusReady(current, options))) {
    return null;
  }
  const spec = buildSessionSpec(current, target as ActiveMode, readPreferences(), overrides);
  return applySession(spec, sync);
}

export async function extendActive(
  current: AwakeStatus,
  addSeconds: number,
  skipSync?: "menu-bar" | "toggle",
): Promise<AwakeStatus> {
  const spec = buildExtendedSpec(current, addSeconds, readPreferences());
  return applySession(spec, { skipSync });
}
