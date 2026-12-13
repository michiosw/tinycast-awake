import assert from "node:assert/strict";
import { describe, test } from "node:test";
import { eyeFrame, eyeSource, nextEyeFrame, OPEN } from "./eye";
import {
  type AwakeStatus,
  buildExtendedSpec,
  buildSessionSpec,
  menuBarTitle,
  menuIcon,
  nextToggleTarget,
  sessionScopeLabel,
  statusHeadline,
} from "./state";
import { formatDuration, parseQuickInput } from "./time";

function makeStatus(overrides: Partial<AwakeStatus> = {}): AwakeStatus {
  return {
    session: {
      mode: "off",
      kind: "indefinite",
      batteryFloor: 20,
      thermalGuard: true,
    },
    phase: "inactive",
    remainingSeconds: null,
    batteryPercentage: 80,
    onACPower: true,
    orphanedDisableSleep: false,
    onPlusHelperInstalled: true,
    reduceMotion: false,
    error: null,
    errorCode: null,
    ...overrides,
  };
}

describe("menu bar eye", () => {
  test("distinguishes inactive, active and paused sessions", () => {
    const status = makeStatus();
    assert.equal(menuIcon(status), "off");
    for (const mode of ["on", "on-plus"] as const) {
      const session = { ...status.session, mode };
      assert.equal(menuIcon(makeStatus({ session, phase: "active" })), mode);
      assert.equal(menuIcon(makeStatus({ session, phase: "paused-battery" })), "paused");
      assert.equal(menuIcon(makeStatus({ session, phase: "paused-thermal" })), "paused");
      assert.equal(menuIcon(makeStatus({ session, phase: "inactive" })), "off");
    }
  });

  test("closes through the same assets in reverse and can reopen mid-transition", () => {
    for (const icon of ["on", "on-plus", "paused"] as const) {
      let frame = eyeFrame("off");
      const sources = [eyeSource(frame)];
      for (let step = 1; step <= OPEN; step++) {
        frame = nextEyeFrame(frame, icon);
        sources.push(eyeSource(frame));
      }
      assert.deepEqual(frame, eyeFrame(icon));
      assert.equal(new Set(sources).size, OPEN + 1);
      for (let step = OPEN - 1; step >= 0; step--) {
        const previous = frame;
        frame = nextEyeFrame(frame, "off");
        assert.equal(eyeSource(frame), sources[step]);
        assert.deepEqual(nextEyeFrame(frame, icon), previous);
      }
      assert.deepEqual(frame, eyeFrame("off"));
    }
  });

  test("switches active symbols without blinking", () => {
    assert.deepEqual(nextEyeFrame(eyeFrame("on"), "on-plus"), eyeFrame("on-plus"));
    assert.deepEqual(nextEyeFrame(eyeFrame("on-plus"), "paused"), eyeFrame("paused"));
  });
});

describe("parseQuickInput", () => {
  const now = new Date(2026, 11, 11, 15, 0, 0);

  test("parses off, mode-only, and indefinite commands", () => {
    assert.equal(parseQuickInput("off", now)?.kind, "off");
    assert.equal(parseQuickInput("STOP", now)?.explicitMode, "off");
    assert.deepEqual(parseQuickInput("on", now), { explicitMode: "on", kind: "indefinite", label: "Indefinitely" });
    assert.deepEqual(parseQuickInput("on+", now), { explicitMode: "on-plus", kind: "indefinite", label: "Indefinitely" });
    assert.equal(parseQuickInput("lid", now)?.explicitMode, "on-plus");
    assert.equal(parseQuickInput("inf", now)?.kind, "indefinite");
  });

  test("parses durations with and without mode prefix", () => {
    assert.equal(parseQuickInput("45m", now)?.seconds, 2700);
    assert.equal(parseQuickInput("on+ 2h30m", now)?.seconds, 9000);
    assert.equal(parseQuickInput("on+ 2h30m", now)?.explicitMode, "on-plus");
    assert.equal(parseQuickInput("on 1.5h", now)?.seconds, 5400);
    assert.equal(parseQuickInput("on 1.5h", now)?.explicitMode, "on");
  });

  test("parses clock times and rolls past times to tomorrow", () => {
    const fivePm = parseQuickInput("5pm", now);
    assert.equal(fivePm?.kind, "until");
    assert.equal(new Date((fivePm?.untilEpoch ?? 0) * 1000).getHours(), 17);

    const sixThirty = parseQuickInput("on+ until 18:30", now);
    assert.equal(sixThirty?.explicitMode, "on-plus");
    assert.equal(new Date((sixThirty?.untilEpoch ?? 0) * 1000).getHours(), 18);
    assert.equal(new Date((sixThirty?.untilEpoch ?? 0) * 1000).getMinutes(), 30);

    const tomorrow = parseQuickInput("2pm", now);
    assert.equal(new Date((tomorrow?.untilEpoch ?? 0) * 1000).getDate(), 12);
  });

  test("ignores arbitrary words and bare numbers", () => {
    assert.equal(parseQuickInput("xcode", now), null);
    assert.equal(parseQuickInput("2", now), null);
  });
});

describe("formatDuration", () => {
  test("formats seconds consistently", () => {
    assert.equal(formatDuration(30), "< 1m");
    assert.equal(formatDuration(900), "15m");
    assert.equal(formatDuration(3600), "1h");
    assert.equal(formatDuration(5400), "1h 30m");
  });
});

describe("session builders and state transitions", () => {
  const prefs = { batteryFloor: 20, thermalGuard: true };
  const nowSec = 1_800_000_000;
  test("rejects a deadline that expired during approval", () => {
    assert.throws(() => buildSessionSpec(null, "on-plus", prefs, { untilEpoch: nowSec }, nowSec + 1), /future/);
  });

  test("preserves active timer when switching On <-> On+ and resets on forceIndefinite", () => {
    const timedOnPlus = makeStatus({
      phase: "active",
      remainingSeconds: 1800,
      session: {
        mode: "on-plus",
        kind: "duration",
        durationSeconds: 3600,
        endsAtEpoch: nowSec + 1800,
        batteryFloor: 20,
        thermalGuard: true,
      },
    });

    const switched = buildSessionSpec(timedOnPlus, "on", prefs, {}, nowSec);
    assert.equal(switched.mode, "on");
    assert.equal(switched.kind, "duration");
    assert.equal(switched.endsAtEpoch, nowSec + 1800);

    const backToIndefinite = buildSessionSpec(timedOnPlus, "on-plus", prefs, { forceIndefinite: true }, nowSec);
    assert.equal(backToIndefinite.mode, "on-plus");
    assert.equal(backToIndefinite.kind, "indefinite");
    assert.equal(backToIndefinite.endsAtEpoch, undefined);
  });

  test("extends timed session without losing until kind", () => {
    const untilSession = makeStatus({
      phase: "active",
      session: {
        mode: "on-plus",
        kind: "until",
        durationSeconds: 3600,
        endsAtEpoch: nowSec + 1200,
        batteryFloor: 20,
        thermalGuard: true,
      },
    });
    const extended = buildExtendedSpec(untilSession, 1800, prefs, nowSec);
    assert.equal(extended.kind, "until");
    assert.equal(extended.endsAtEpoch, nowSec + 3000);
    assert.equal(extended.durationSeconds, 5400);
  });

  test("computes toggle transitions and menu bar labels", () => {
    const off = makeStatus();
    const on = makeStatus({
      phase: "active",
      session: { mode: "on", kind: "indefinite", batteryFloor: 20, thermalGuard: true },
    });
    const onPlus = makeStatus({
      phase: "active",
      remainingSeconds: 2700,
      session: { mode: "on-plus", kind: "duration", endsAtEpoch: nowSec + 2700, batteryFloor: 20, thermalGuard: true },
    });

    assert.equal(nextToggleTarget(off, "on-plus"), "on-plus");
    assert.equal(nextToggleTarget(onPlus, "on-plus"), "off");
    assert.equal(nextToggleTarget(off, "cycle"), "on");
    assert.equal(nextToggleTarget(on, "cycle"), "on-plus");
    assert.equal(nextToggleTarget(onPlus, "cycle"), "off");

    assert.equal(menuBarTitle(off, "mode-and-timer"), undefined);
    assert.equal(menuBarTitle(on, "mode-and-timer"), "On");
    assert.equal(menuBarTitle(onPlus, "mode-and-timer", new Date(nowSec * 1000)), "On+ · 45m");
    assert.equal(menuBarTitle(onPlus, "timer-only", new Date(nowSec * 1000)), "45m");
    assert.equal(menuBarTitle(onPlus, "timer-only", new Date((nowSec + 300) * 1000)), "40m");
    assert.equal(menuBarTitle(off, "icon-only"), undefined);
    assert.equal(menuBarTitle(on, "icon-only"), undefined);
    assert.equal(menuBarTitle(onPlus, "icon-only"), undefined);
    assert.equal(menuBarTitle({ ...onPlus, phase: "paused-thermal" }, "icon-only"), undefined);
    assert.equal(menuBarTitle({ ...off, orphanedDisableSleep: true }, "icon-only"), "!");
    assert.equal(statusHeadline(on), "On · Indefinitely");
    assert.match(statusHeadline(onPlus, new Date(nowSec * 1000)), /^On\+ · 45m left/);
    assert.equal(sessionScopeLabel(on), "Indefinitely");
  });
});
