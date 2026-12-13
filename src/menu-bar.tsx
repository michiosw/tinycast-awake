import {
  Color,
  Icon,
  launchCommand,
  LaunchType,
  MenuBarExtra,
  openExtensionPreferences,
  showHUD,
} from "@raycast/api";
import { type ComponentProps, useCallback, useEffect, useState } from "react";
import { activateMode, extendActive } from "./lib/actions";
import { freshRefreshContext, getRefreshStatus, readPreferences, type RefreshProps, repairPower } from "./lib/daemon";
import { eyeFrame, eyeSource, FRAME_MS, nextEyeFrame } from "./lib/eye";
import {
  type AwakeStatus,
  hudSummary,
  isActive,
  menuBarTitle,
  menuIcon,
  type MenuIcon,
  remainingSeconds,
  type SessionOverrides,
  sessionScopeLabel,
  statusHeadline,
} from "./lib/state";
import { type ActiveMode, type AwakeMode, DURATION_PRESETS, formatDuration } from "./lib/time";

type AnimatedMenuProps = Omit<ComponentProps<typeof MenuBarExtra>, "icon"> & {
  status: AwakeStatus | null;
  previousIcon?: MenuIcon;
};

function AnimatedMenuBar({ status, previousIcon, ...props }: AnimatedMenuProps) {
  const target = status && menuIcon(status);
  const reduceMotion = status?.reduceMotion;
  const [frame, setFrame] = useState(() => target && eyeFrame(previousIcon ?? target));

  useEffect(() => {
    if (!target) return;
    const end = eyeFrame(target);
    if (!frame || reduceMotion || frame.step === end.step) {
      if (frame?.icon !== target || frame.step !== end.step) setFrame(end);
      return;
    }
    const timer = setTimeout(() => setFrame(nextEyeFrame(frame, target)), FRAME_MS);
    return () => clearTimeout(timer);
  }, [target, reduceMotion, frame]);

  const source = eyeSource(frame && !reduceMotion ? frame : eyeFrame(target ?? "off"));
  return <MenuBarExtra {...props} icon={{ source, tintColor: Color.PrimaryText }} />;
}

export default function MenuBarCommand({ launchContext }: RefreshProps) {
  const [initial] = useState(() => freshRefreshContext(launchContext));
  const [status, setStatus] = useState<AwakeStatus | null>(initial?.status ?? null);
  const [isLoading, setIsLoading] = useState(!initial);
  const [errorMessage, setErrorMessage] = useState<string | null>(null);
  const prefs = readPreferences();

  useEffect(() => {
    let active = true;
    getRefreshStatus(launchContext)
      .then((next) => {
        if (!active) return;
        setStatus(next);
        setErrorMessage(null);
      })
      .catch((error) => {
        if (active) setErrorMessage(error instanceof Error ? error.message : String(error));
      })
      .finally(() => {
        if (active) setIsLoading(false);
      });
    return () => { active = false; };
  }, [launchContext]);

  const run = useCallback(async (operation: () => Promise<AwakeStatus | null>) => {
    try {
      const next = await operation();
      if (!next) return;
      setStatus(next);
      if (next.error) {
        await showHUD(next.errorCode === "user_canceled" ? "Canceled" : `Awake: ${next.error}`);
        return;
      }
      await showHUD(hudSummary(next));
    } catch (error) {
      await showHUD(`Awake failed: ${error instanceof Error ? error.message : String(error)}`);
    }
  }, []);

  const active = isActive(status);
  const isOn = active && status.session.mode === "on";
  const isOnPlus = active && status.session.mode === "on-plus";
  const targetMode: ActiveMode = isOn ? "on" : "on-plus";
  const isTimed = Boolean(active && status.session.endsAtEpoch);

  const selectMode = (mode: AwakeMode, overrides?: SessionOverrides) =>
    run(() => activateMode(status, mode, overrides, { skipSync: "menu-bar", onStatus: setStatus }));

  const openPicker = (openView: "until" | "app") =>
    launchCommand({ name: "awake", type: LaunchType.UserInitiated, context: { openView, mode: targetMode } });

  const timerTitle = isTimed && status ? `Timer · ${formatDuration(remainingSeconds(status))}` : "Timer";
  const appItemTitle =
    active && status.session.kind === "app" && status.session.watchAppName
      ? `While ${status.session.watchAppName} Runs`
      : "While App Runs…";

  return (
    <AnimatedMenuBar
      status={status}
      previousIcon={initial?.previousIcon}
      isLoading={isLoading}
      title={status ? menuBarTitle(status, prefs.menuBarLabel) : undefined}
      tooltip={status ? statusHeadline(status) : "Awake"}
    >
      {errorMessage ? (
        <MenuBarExtra.Item title={`Error: ${errorMessage}`} />
      ) : (
        <>
          <MenuBarExtra.Section>
            {status?.error && <MenuBarExtra.Item title={status.error} icon={Icon.ExclamationMark} />}
            {status?.orphanedDisableSleep && (
              <MenuBarExtra.Item
                title="Restore Normal Sleep"
                icon={Icon.ExclamationMark}
                onAction={() => run(() => repairPower("menu-bar"))}
              />
            )}
            <MenuBarExtra.Item
              title="Off"
              icon={!active ? Icon.Checkmark : undefined}
              onAction={() => selectMode("off")}
            />
            <MenuBarExtra.Item
              title="On"
              subtitle={isOn && status.phase !== "active" ? sessionScopeLabel(status) : undefined}
              icon={isOn ? Icon.Checkmark : undefined}
              onAction={() => selectMode("on")}
            />
            <MenuBarExtra.Item
              title="On+"
              subtitle={isOnPlus && status.phase !== "active" ? sessionScopeLabel(status) : "Lid can be closed"}
              icon={isOnPlus ? Icon.Checkmark : undefined}
              onAction={() => selectMode("on-plus")}
            />
          </MenuBarExtra.Section>

          <MenuBarExtra.Section>
            <MenuBarExtra.Submenu title={timerTitle}>
              <MenuBarExtra.Item
                title="Indefinitely"
                icon={active && status.session.kind === "indefinite" ? Icon.Checkmark : undefined}
                onAction={() => selectMode(targetMode, { forceIndefinite: true })}
              />
              {isTimed && status && (
                <>
                  <MenuBarExtra.Separator />
                  <MenuBarExtra.Item
                    title="+30 Minutes"
                    onAction={() => run(() => extendActive(status, 1800, "menu-bar"))}
                  />
                  <MenuBarExtra.Item
                    title="+1 Hour"
                    onAction={() => run(() => extendActive(status, 3600, "menu-bar"))}
                  />
                </>
              )}
              <MenuBarExtra.Separator />
              {DURATION_PRESETS.map((preset) => (
                <MenuBarExtra.Item
                  key={preset.shortLabel}
                  title={preset.label}
                  icon={
                    active && status.session.kind === "duration" && status.session.durationSeconds === preset.seconds
                      ? Icon.Checkmark
                      : undefined
                  }
                  onAction={() => selectMode(targetMode, { seconds: preset.seconds })}
                />
              ))}
            </MenuBarExtra.Submenu>
            <MenuBarExtra.Item
              title="Until Time…"
              icon={active && status.session.kind === "until" ? Icon.Checkmark : undefined}
              onAction={() => openPicker("until")}
            />
            <MenuBarExtra.Item
              title={appItemTitle}
              icon={active && status.session.kind === "app" ? Icon.Checkmark : undefined}
              onAction={() => openPicker("app")}
            />
          </MenuBarExtra.Section>

          <MenuBarExtra.Section>
            <MenuBarExtra.Item title="Settings…" onAction={openExtensionPreferences} />
          </MenuBarExtra.Section>
        </>
      )}
    </AnimatedMenuBar>
  );
}
