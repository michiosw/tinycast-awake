import {
  Action,
  ActionPanel,
  Alert,
  Color,
  confirmAlert,
  Form,
  Icon,
  LaunchProps,
  List,
  openExtensionPreferences,
  popToRoot,
  showHUD,
  showToast,
  Toast,
  useNavigation,
} from "@raycast/api";
import { useCallback, useEffect, useMemo, useState } from "react";
import { activateMode, ensureOnPlusReady, extendActive } from "./lib/actions";
import { getRunningApps, getStatus, repairPower, type RunningApp, uninstallOnPlus } from "./lib/daemon";
import { eyeFrame, eyeSource } from "./lib/eye";
import {
  type AwakeStatus,
  hudSummary,
  isActive,
  modeTitle,
  type SessionOverrides,
  sessionScopeLabel,
  statusHeadline,
} from "./lib/state";
import {
  type ActiveMode,
  type AwakeMode,
  DURATION_PRESETS,
  formatClockTime,
  type ParsedQuickInput,
  parseQuickInput,
} from "./lib/time";

function quickOverrides(parsed: ParsedQuickInput): SessionOverrides {
  return { seconds: parsed.seconds, untilEpoch: parsed.untilEpoch, forceIndefinite: parsed.kind === "indefinite" };
}

function badgeColor(status: AwakeStatus): Color {
  if (status.orphanedDisableSleep) return Color.Red;
  if (status.phase === "paused-battery" || status.phase === "paused-thermal") return Color.Orange;
  return status.session.mode === "on-plus" ? Color.Purple : status.session.mode === "on" ? Color.Green : Color.SecondaryText;
}

function stateSubtitle(mode: ActiveMode, status: AwakeStatus | null, selected: boolean): string | undefined {
  const base = mode === "on-plus" ? "Lid can be closed" : undefined;
  if (!selected || !status) return base;
  if (status.phase === "active" && status.session.kind === "indefinite") return base;
  const scope = sessionScopeLabel(status);
  return base ? `${base} · ${scope}` : scope;
}

function stateActionTitle(mode: ActiveMode, active: boolean, selected: boolean, timed: boolean, ready: boolean): string {
  if (timed) return `Keep ${modeTitle(mode)} Indefinitely`;
  if (active && !selected) return `Switch to ${modeTitle(mode)}`;
  if (mode === "on-plus" && !ready) return "Enable & Start On+";
  return `Set ${modeTitle(mode)}`;
}

export default function AwakeCommand(
  props: LaunchProps<{
    arguments: { input?: string };
    launchContext?: { openView?: "until" | "app"; mode?: ActiveMode };
  }>,
) {
  const { push } = useNavigation();
  const [status, setStatus] = useState<AwakeStatus | null>(null);
  const [isLoading, setIsLoading] = useState(true);
  const [searchText, setSearchText] = useState("");
  const [handledInitial, setHandledInitial] = useState(false);
  const initialInput = props.arguments?.input?.trim() ?? "";
  const parsedInitial = useMemo(() => parseQuickInput(initialInput), [initialInput]);

  useEffect(() => {
    getStatus()
      .then(setStatus)
      .catch((err) => showToast({ style: Toast.Style.Failure, title: "Failed to read Awake status", message: String(err) }))
      .finally(() => setIsLoading(false));
  }, []);

  const run = useCallback(async (operation: () => Promise<AwakeStatus | null>, closeAfter = true) => {
    try {
      const next = await operation();
      if (!next) return;
      setStatus(next);
      if (next.error) {
        await showToast({ style: Toast.Style.Failure, title: "Awake error", message: next.error });
        return;
      }
      if (closeAfter) {
        await showHUD(hudSummary(next));
        await popToRoot();
      } else {
        await showToast({ style: Toast.Style.Success, title: statusHeadline(next) });
      }
    } catch (err) {
      await showToast({
        style: Toast.Style.Failure,
        title: "Awake failed",
        message: err instanceof Error ? err.message : String(err),
      });
    }
  }, []);

  const selectMode = useCallback(
    (target: AwakeMode, overrides: SessionOverrides = {}, closeAfter = true) =>
      run(() => activateMode(status, target, overrides, { confirmBeforePrompt: true, onStatus: setStatus }), closeAfter),
    [run, status],
  );

  const openSubview = useCallback(
    (view: "until" | "app", mode: ActiveMode) => {
      const onPick = (overrides: SessionOverrides) => selectMode(mode, overrides, true);
      push(view === "until" ? <UntilTimeForm mode={mode} onSubmit={onPick} /> : <AppPickerList mode={mode} onSelect={onPick} />);
    },
    [push, selectMode],
  );

  useEffect(() => {
    if (handledInitial || isLoading) return;
    if (props.launchContext?.openView) {
      setHandledInitial(true);
      openSubview(props.launchContext.openView, props.launchContext.mode ?? "on-plus");
      return;
    }
    if (!initialInput) return;
    setHandledInitial(true);
    if (!parsedInitial) {
      setSearchText(initialInput);
      return;
    }
    if (parsedInitial.kind === "off") void selectMode("off");
    else void selectMode(parsedInitial.explicitMode === "on" ? "on" : "on-plus", quickOverrides(parsedInitial));
  }, [handledInitial, isLoading, openSubview, initialInput, parsedInitial, props.launchContext, selectMode]);

  const parsedSearch = useMemo(() => parseQuickInput(searchText), [searchText]);
  const active = isActive(status);
  const isTimed = Boolean(active && status.session.endsAtEpoch);
  const onPlusReady = status?.onPlusHelperInstalled ?? false;
  const primaryMode: ActiveMode = active && status.session.mode === "on" ? "on" : "on-plus";
  const alternateMode: ActiveMode = primaryMode === "on" ? "on-plus" : "on";

  const maintenance = (
    <ActionPanel.Section title="Maintenance">
      <Action title="Settings" icon={Icon.Gear} onAction={openExtensionPreferences} />
      {onPlusReady ? (
        <Action
          title="Remove On+ Helper"
          icon={Icon.Trash}
          style={Action.Style.Destructive}
          onAction={async () => {
            const ok = await confirmAlert({
              title: "Remove On+ Helper?",
              message: "Stops Awake, restores settings changed by Awake, and removes the On+ helper.",
              primaryAction: { title: "Remove Helper", style: Alert.ActionStyle.Destructive },
            });
            if (ok) await run(() => uninstallOnPlus(), false);
          }}
        />
      ) : (
        <Action
          title="Enable On+ Helper"
          icon={Icon.LockUnlocked}
          onAction={() => ensureOnPlusReady(status, { confirmBeforePrompt: true, onStatus: setStatus })}
        />
      )}
      <Action title="Repair Sleep & Brightness" icon={Icon.Sun} onAction={() => run(() => repairPower(), false)} />
    </ActionPanel.Section>
  );

  const dualActions = (primaryTitle: string, altTitle: string, onPrimary: () => void, onAlt: () => void) => (
    <ActionPanel>
      <Action title={primaryTitle} onAction={onPrimary} />
      <Action title={altTitle} shortcut={{ modifiers: ["cmd"], key: "return" }} onAction={onAlt} />
      {maintenance}
    </ActionPanel>
  );

  const quickModes: ActiveMode[] =
    !parsedSearch || parsedSearch.kind === "off"
      ? []
      : parsedSearch.explicitMode === "on"
        ? ["on"]
        : parsedSearch.explicitMode === "on-plus"
          ? ["on-plus"]
          : ["on-plus", "on"];

  return (
    <List
      isLoading={isLoading}
      searchText={searchText}
      onSearchTextChange={setSearchText}
      filtering={parsedSearch === null}
      searchBarPlaceholder="45m, 2h, 5pm, inf, on 1h, on+ 4h, off"
    >
      {status?.error && (
        <List.Item id="awake-error" title={status.error} icon={{ source: Icon.ExclamationMark, tintColor: Color.Red }} />
      )}
      {status?.orphanedDisableSleep && (
        <List.Section title="Attention">
          <List.Item
            id="recover-sleep"
            icon={{ source: Icon.ExclamationMark, tintColor: Color.Red }}
            title="Restore Normal Sleep"
            subtitle="SleepDisabled is still enabled"
            accessories={[{ tag: { value: "Fix", color: Color.Red } }]}
            actions={
              <ActionPanel>
                <Action title="Restore Normal Sleep" icon={Icon.CheckCircle} onAction={() => run(() => repairPower(), false)} />
              </ActionPanel>
            }
          />
        </List.Section>
      )}

      {parsedSearch && (
        <List.Section title="Quick Action">
          {parsedSearch.kind === "off" ? (
            <List.Item
              id="quick-off"
              icon={{ source: eyeSource(eyeFrame("off")), tintColor: Color.SecondaryText }}
              title="Off"
              actions={<ActionPanel><Action title="Turn Off" onAction={() => selectMode("off")} /></ActionPanel>}
            />
          ) : (
            quickModes.map((mode) => (
              <List.Item
                key={mode}
                id={`quick-${mode}`}
                icon={{ source: eyeSource(eyeFrame(mode)), tintColor: Color.PrimaryText }}
                title={`${modeTitle(mode)} · ${parsedSearch.label}`}
                subtitle={mode === "on-plus" ? "Lid can be closed" : undefined}
                actions={
                  <ActionPanel>
                    <Action
                      title={`Start ${modeTitle(mode)} · ${parsedSearch.label}`}
                      onAction={() => selectMode(mode, quickOverrides(parsedSearch))}
                    />
                  </ActionPanel>
                }
              />
            ))
          )}
        </List.Section>
      )}

      <List.Section title="State">
        <List.Item
          id="state-off"
          icon={{ source: eyeSource(eyeFrame("off")), tintColor: !active ? Color.PrimaryText : Color.SecondaryText }}
          title="Off"
          keywords={["off", "sleep", "stop"]}
          accessories={!active ? [{ tag: { value: "Active", color: Color.SecondaryText } }] : []}
          actions={<ActionPanel><Action title="Set Off" onAction={() => selectMode("off")} />{maintenance}</ActionPanel>}
        />
        {(["on", "on-plus"] as const).map((mode) => {
          const selected = active && status.session.mode === mode;
          const timed = selected && status.session.kind !== "indefinite";
          const tint = selected ? (mode === "on-plus" ? Color.Purple : Color.Green) : Color.SecondaryText;
          const accessories = selected
            ? [{ tag: { value: status.phase === "active" ? "Active" : "Paused", color: badgeColor(status) } }]
            : mode === "on-plus" && !onPlusReady
              ? [{ tag: { value: "Setup", color: Color.Orange } }]
              : [];

          return (
            <List.Item
              key={mode}
              id={`state-${mode}`}
              icon={{ source: eyeSource(eyeFrame(mode)), tintColor: tint }}
              title={modeTitle(mode)}
              subtitle={stateSubtitle(mode, status, selected)}
              keywords={mode === "on-plus" ? ["on+", "lid", "closed", "clamshell"] : ["on", "awake", "open", "screen"]}
              accessories={accessories}
              actions={
                <ActionPanel>
                  <Action
                    title={stateActionTitle(mode, active, selected, timed, onPlusReady)}
                    onAction={() => selectMode(mode, { forceIndefinite: timed })}
                  />
                  {isTimed && status && (
                    <Action
                      title="Add 30 Minutes"
                      shortcut={{ modifiers: ["cmd"], key: "e" }}
                      onAction={() => run(() => extendActive(status, 1800), false)}
                    />
                  )}
                  {maintenance}
                </ActionPanel>
              }
            />
          );
        })}
      </List.Section>

      <List.Section title="Timer" subtitle={`Starts ${modeTitle(primaryMode)} · ⌘↩ for ${modeTitle(alternateMode)}`}>
        {active && status.session.kind !== "indefinite" && (
          <List.Item
            id="timer-indefinite"
            icon={{ source: Icon.Clock, tintColor: Color.PrimaryText }}
            title="Indefinitely"
            subtitle={`Clear timer · stay ${modeTitle(primaryMode)}`}
            keywords={["indefinitely", "forever", "infinity", "clear timer"]}
            actions={dualActions(
              `Keep ${modeTitle(primaryMode)} Indefinitely`,
              `Keep ${modeTitle(alternateMode)} Indefinitely`,
              () => selectMode(primaryMode, { forceIndefinite: true }),
              () => selectMode(alternateMode, { forceIndefinite: true }),
            )}
          />
        )}
        {DURATION_PRESETS.map((preset) => (
          <List.Item
            key={preset.shortLabel}
            id={`timer-${preset.shortLabel}`}
            icon={{ source: Icon.Clock, tintColor: Color.SecondaryText }}
            title={preset.label}
            subtitle={`Until ${formatClockTime(new Date(Date.now() + preset.seconds * 1000))}`}
            keywords={[preset.shortLabel, preset.label.toLowerCase(), "timer"]}
            actions={dualActions(
              `Start ${modeTitle(primaryMode)} · ${preset.label}`,
              `Start ${modeTitle(alternateMode)} · ${preset.label}`,
              () => selectMode(primaryMode, { seconds: preset.seconds }),
              () => selectMode(alternateMode, { seconds: preset.seconds }),
            )}
          />
        ))}
        <List.Item
          id="timer-until"
          icon={{ source: Icon.Calendar, tintColor: Color.SecondaryText }}
          title="Until Time…"
          keywords={["until", "time", "clock"]}
          actions={dualActions(
            `Until Time (${modeTitle(primaryMode)})`,
            `Until Time (${modeTitle(alternateMode)})`,
            () => openSubview("until", primaryMode),
            () => openSubview("until", alternateMode),
          )}
        />
        <List.Item
          id="timer-app"
          icon={{ source: Icon.AppWindow, tintColor: Color.SecondaryText }}
          title="While App Runs…"
          keywords={["while", "app", "running"]}
          actions={dualActions(
            `While App Runs (${modeTitle(primaryMode)})`,
            `While App Runs (${modeTitle(alternateMode)})`,
            () => openSubview("app", primaryMode),
            () => openSubview("app", alternateMode),
          )}
        />
      </List.Section>
    </List>
  );
}

function UntilTimeForm({ mode, onSubmit }: { mode: ActiveMode; onSubmit: (o: SessionOverrides) => Promise<void> }) {
  const defaultTarget = useMemo(() => {
    const d = new Date();
    d.setHours(d.getHours() + 1, 0, 0, 0);
    return d;
  }, []);

  return (
    <Form
      navigationTitle={`${modeTitle(mode)} · Until Time`}
      actions={
        <ActionPanel>
          <Action.SubmitForm
            title={`Start ${modeTitle(mode)}`}
            onSubmit={async ({ target }: { target: Date | null }) => {
              if (!target || target.getTime() <= Date.now()) {
                await showToast({ style: Toast.Style.Failure, title: "Choose a future time" });
                return;
              }
              await onSubmit({ untilEpoch: target.getTime() / 1000 });
            }}
          />
        </ActionPanel>
      }
    >
      <Form.DatePicker id="target" title="Until" type={Form.DatePicker.Type.DateTime} defaultValue={defaultTarget} min={new Date(Date.now() + 60_000)} />
    </Form>
  );
}

function AppPickerList({ mode, onSelect }: { mode: ActiveMode; onSelect: (o: SessionOverrides) => Promise<void> }) {
  const [apps, setApps] = useState<RunningApp[]>([]);
  const [isLoading, setIsLoading] = useState(true);

  useEffect(() => {
    getRunningApps()
      .then(setApps)
      .catch((err) => showToast({ style: Toast.Style.Failure, title: "Could not list running apps", message: String(err) }))
      .finally(() => setIsLoading(false));
  }, []);

  return (
    <List isLoading={isLoading} navigationTitle={`${modeTitle(mode)} · While App Runs`} searchBarPlaceholder="Filter apps…">
      {apps.map((app) => (
        <List.Item
          key={String(app.pid)}
          icon={app.bundlePath ? { fileIcon: app.bundlePath } : Icon.AppWindow}
          title={app.name}
          actions={
            <ActionPanel>
              <Action
                title={`Start ${modeTitle(mode)} While ${app.name} Runs`}
                onAction={() => onSelect({ watchPid: app.pid, watchAppName: app.name })}
              />
            </ActionPanel>
          }
        />
      ))}
    </List>
  );
}
