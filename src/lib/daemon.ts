import { environment, getPreferenceValues, launchCommand, type LaunchProps, LaunchType } from "@raycast/api";
import { execFile } from "node:child_process";
import { join } from "node:path";
import type { AwakeStatus, GuardPreferences, MenuBarStyle, MenuIcon, SessionSpec, ToggleMode } from "./state";

export interface RunningApp {
  pid: number;
  name: string;
  bundlePath: string | null;
}

export interface Preferences extends GuardPreferences {
  toggleMode: ToggleMode;
  menuBarLabel: MenuBarStyle;
}

export function readPreferences(): Preferences {
  const raw = getPreferenceValues<{
    toggleMode?: ToggleMode;
    batteryFloor?: string;
    thermalGuard?: boolean;
    menuBarLabel?: MenuBarStyle;
  }>();
  const parsedFloor = Number.parseInt(raw.batteryFloor ?? "20", 10);
  const toggleMode: ToggleMode =
    raw.toggleMode === "on" || raw.toggleMode === "cycle" || raw.toggleMode === "on-plus" ? raw.toggleMode : "on-plus";

  return {
    toggleMode,
    batteryFloor: Number.isFinite(parsedFloor) ? Math.max(0, Math.min(95, parsedFloor)) : 20,
    thermalGuard: raw.thermalGuard ?? true,
    menuBarLabel: raw.menuBarLabel ?? "icon-only",
  };
}

function runDaemon<T>(args: string[], timeoutMs = 16000): Promise<T> {
  return new Promise((resolve, reject) => {
    execFile(
      join(environment.assetsPath, "awake-daemon"),
      args,
      { encoding: "utf8", timeout: timeoutMs, maxBuffer: 4 * 1024 * 1024 },
      (error, stdout, stderr) => {
        const trimmed = (stdout ?? "").trim();
        if (trimmed) {
          try {
            resolve(JSON.parse(trimmed) as T);
            return;
          } catch {
            // Fall through to error handling.
          }
        }
        reject(new Error((stderr || error?.message || "awake-daemon failed").trim()));
      },
    );
  });
}

const stateArgs = () => ["--state-dir", environment.supportPath];

export type RefreshProps = LaunchProps<{
  launchContext: { status: AwakeStatus; refreshedAt: number; previousIcon?: MenuIcon };
}>;

export function freshRefreshContext(context: RefreshProps["launchContext"]) {
  if (environment.launchType === LaunchType.Background && context?.status) {
    const age = Date.now() - context.refreshedAt;
    if (age >= 0 && age < 5000) return context;
  }
}

export async function getRefreshStatus(context: RefreshProps["launchContext"]): Promise<AwakeStatus> {
  return freshRefreshContext(context)?.status ?? getStatus();
}

interface MutationOptions {
  timeoutMs?: number;
  skipSync?: "menu-bar" | "toggle";
  previousIcon?: MenuIcon;
}

async function syncBackgroundSurfaces(status: AwakeStatus, { skipSync, previousIcon }: MutationOptions): Promise<void> {
  const commands = (["menu-bar", "toggle"] as const).filter((name) => name !== skipSync);
  const context = { status, refreshedAt: Date.now(), previousIcon };
  await Promise.allSettled(commands.map((name) => launchCommand({ name, type: LaunchType.Background, context })));
}

async function mutate(args: string[], opts: MutationOptions): Promise<AwakeStatus> {
  const status = await runDaemon<AwakeStatus>(args, opts.timeoutMs);
  if (!status.error) await syncBackgroundSurfaces(status, opts);
  return status;
}

export const getStatus = () => runDaemon<AwakeStatus>(["status", ...stateArgs()]);
export const getRunningApps = () => runDaemon<RunningApp[]>(["apps"]);

export const applySession = (spec: SessionSpec, options: MutationOptions) =>
  mutate(["apply", JSON.stringify(spec), ...stateArgs()], options);

export const stopSession = (options: MutationOptions) => mutate(["stop", ...stateArgs()], options);

export const repairPower = (skipSync?: "menu-bar" | "toggle") =>
  mutate(["repair", ...stateArgs()], { skipSync });

export const installOnPlus = (skipSync?: "menu-bar" | "toggle") =>
  mutate(["install-on-plus", ...stateArgs()], { timeoutMs: 130_000, skipSync });

export const uninstallOnPlus = (skipSync?: "menu-bar" | "toggle") =>
  mutate(["uninstall-on-plus", ...stateArgs()], { timeoutMs: 130_000, skipSync });
