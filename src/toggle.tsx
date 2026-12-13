import { environment, LaunchType, showHUD, updateCommandMetadata } from "@raycast/api";
import { activateMode } from "./lib/actions";
import { getRefreshStatus, getStatus, readPreferences, type RefreshProps } from "./lib/daemon";
import { hudSummary, nextToggleTarget, statusHeadline } from "./lib/state";

export default async function ToggleCommand({ launchContext }: RefreshProps) {
  if (environment.launchType === LaunchType.Background) {
    try {
      const status = await getRefreshStatus(launchContext);
      if (!status.error) await updateCommandMetadata({ subtitle: statusHeadline(status) });
    } catch {
      // Quietly ignore transient background refresh errors.
    }
    return;
  }

  try {
    const current = await getStatus();
    if (current.errorCode === "busy" || current.errorCode === "incompatible") {
      await showHUD(`Awake: ${current.error}`);
      return;
    }
    const target = nextToggleTarget(current, readPreferences().toggleMode);
    const next = await activateMode(current, target, {}, { skipSync: "toggle" });
    if (!next) return;

    if (next.error) {
      await showHUD(`Awake: ${next.error}`);
      return;
    }

    await updateCommandMetadata({ subtitle: statusHeadline(next) });
    await showHUD(hudSummary(next));
  } catch (error) {
    await showHUD(`Awake failed: ${error instanceof Error ? error.message : String(error)}`);
  }
}
