import { formatClockTime, formatDuration, type ActiveMode, type AwakeMode } from "./time";

export type SessionPhase = "inactive" | "active" | "paused-battery" | "paused-thermal";
export type SessionKind = "indefinite" | "duration" | "until" | "app";
export type ToggleMode = "on-plus" | "on" | "cycle";
export type MenuBarStyle = "mode-and-timer" | "timer-only" | "icon-only";

export interface SessionSpec {
  mode: AwakeMode;
  kind: SessionKind;
  durationSeconds?: number | null;
  endsAtEpoch?: number | null;
  watchPid?: number | null;
  watchAppName?: string | null;
  batteryFloor: number;
  thermalGuard: boolean;
}

export interface AwakeStatus {
  session: SessionSpec;
  phase: SessionPhase;
  remainingSeconds: number | null;
  batteryPercentage: number | null;
  onACPower: boolean;
  orphanedDisableSleep: boolean;
  onPlusHelperInstalled: boolean;
  reduceMotion: boolean;
  error: string | null;
  errorCode: string | null;
}

export interface GuardPreferences {
  batteryFloor: number;
  thermalGuard: boolean;
}

export interface SessionOverrides {
  seconds?: number;
  untilEpoch?: number;
  watchPid?: number;
  watchAppName?: string;
  forceIndefinite?: boolean;
}

const MODE_LABELS: Record<AwakeMode, string> = {
  off: "Off",
  on: "On",
  "on-plus": "On+",
};

export const modeTitle = (mode: AwakeMode): string => MODE_LABELS[mode];

export function isActive(status: AwakeStatus | null): status is AwakeStatus {
  return Boolean(status && status.session.mode !== "off" && status.phase !== "inactive");
}

export function remainingSeconds(status: AwakeStatus, now: Date = new Date()): number {
  const end = status.session.endsAtEpoch;
  return end == null ? status.remainingSeconds ?? 0 : Math.max(0, Math.ceil(end - now.getTime() / 1000));
}

export function buildSessionSpec(
  current: AwakeStatus | null,
  mode: ActiveMode,
  prefs: GuardPreferences,
  overrides: SessionOverrides = {},
  nowSeconds: number = Math.floor(Date.now() / 1000),
): SessionSpec {
  const base = {
    mode,
    batteryFloor: prefs.batteryFloor,
    thermalGuard: prefs.thermalGuard,
  };

  if (overrides.watchPid && overrides.watchPid > 0) {
    return { ...base, kind: "app", watchPid: overrides.watchPid, watchAppName: overrides.watchAppName ?? null };
  }
  if (overrides.untilEpoch !== undefined) {
    const untilEpoch = Math.floor(overrides.untilEpoch);
    if (!Number.isSafeInteger(untilEpoch) || untilEpoch <= nowSeconds) {
      throw new Error("Choose an end time in the future.");
    }
    return { ...base, kind: "until", endsAtEpoch: untilEpoch, durationSeconds: untilEpoch - nowSeconds };
  }
  if (overrides.seconds && overrides.seconds > 0) {
    const durationSeconds = Math.floor(overrides.seconds);
    return { ...base, kind: "duration", durationSeconds, endsAtEpoch: nowSeconds + durationSeconds };
  }
  if (overrides.forceIndefinite) {
    return { ...base, kind: "indefinite" };
  }
  if (isActive(current) && current.session.mode !== mode) {
    return { ...current.session, ...base };
  }
  return { ...base, kind: "indefinite" };
}

export function buildExtendedSpec(
  current: AwakeStatus,
  addSeconds: number,
  prefs: GuardPreferences,
  nowSeconds: number = Math.floor(Date.now() / 1000),
): SessionSpec {
  const add = Math.max(60, Math.floor(addSeconds));
  const baseEnd = Math.max(nowSeconds, current.session.endsAtEpoch ?? nowSeconds);
  return {
    mode: current.session.mode,
    kind: current.session.kind === "until" ? "until" : "duration",
    endsAtEpoch: baseEnd + add,
    durationSeconds: (current.session.durationSeconds ?? 0) + add,
    batteryFloor: prefs.batteryFloor,
    thermalGuard: prefs.thermalGuard,
  };
}

export function sessionScopeLabel(status: AwakeStatus, now: Date = new Date()): string {
  if (!isActive(status)) return "Normal macOS sleep";
  if (status.phase === "paused-battery") {
    return status.batteryPercentage !== null
      ? `Paused · ${status.batteryPercentage}% (floor ${status.session.batteryFloor}%)`
      : "Paused · Low battery";
  }
  if (status.phase === "paused-thermal") return "Paused · Thermal guard";
  if (status.session.kind === "app") {
    return status.session.watchAppName ? `While ${status.session.watchAppName} Runs` : "While App Runs";
  }
  if (status.session.endsAtEpoch) {
    const clock = formatClockTime(new Date(status.session.endsAtEpoch * 1000), now);
    const remaining = formatDuration(remainingSeconds(status, now));
    return status.session.kind === "until" ? `Until ${clock} (${remaining} left)` : `${remaining} left · until ${clock}`;
  }
  return "Indefinitely";
}

export function statusHeadline(status: AwakeStatus, now: Date = new Date()): string {
  if (status.orphanedDisableSleep) return "Warning · Lid Sleep Still Disabled";
  if (!isActive(status)) return "Off · Normal macOS Sleep";
  return `${modeTitle(status.session.mode)} · ${sessionScopeLabel(status, now)}`;
}

export type MenuIcon = AwakeMode | "paused";

export function menuIcon(status: AwakeStatus): MenuIcon {
  if (!isActive(status)) return "off";
  return status.phase === "active" ? status.session.mode : "paused";
}

export function menuBarTitle(status: AwakeStatus, style: MenuBarStyle, now: Date = new Date()): string | undefined {
  if (status.orphanedDisableSleep) return "!";
  if (style === "icon-only" || !isActive(status)) return undefined;
  if (status.phase !== "active") return style === "mode-and-timer" ? "Paused" : undefined;

  const timer = status.session.endsAtEpoch
    ? formatDuration(remainingSeconds(status, now))
    : status.session.kind === "app"
      ? (status.session.watchAppName ?? undefined)
      : undefined;

  if (style === "timer-only") return timer;
  const label = modeTitle(status.session.mode);
  return timer ? `${label} · ${timer}` : label;
}

export function hudSummary(status: AwakeStatus, now: Date = new Date()): string {
  if (!isActive(status)) return "Awake: Off · Normal macOS sleep";
  const tag = status.session.mode === "on-plus" ? "On+ (Lid can be closed)" : "On";
  return `Awake: ${tag} · ${sessionScopeLabel(status, now)}`;
}

export function nextToggleTarget(current: AwakeStatus, toggleMode: ToggleMode): AwakeMode {
  const active = isActive(current);
  if (toggleMode === "cycle") {
    if (!active) return "on";
    return current.session.mode === "on" ? "on-plus" : "off";
  }
  return active ? "off" : toggleMode;
}
