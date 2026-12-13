export type AwakeMode = "off" | "on" | "on-plus";
export type ActiveMode = "on" | "on-plus";

export interface ParsedQuickInput {
  explicitMode?: AwakeMode;
  kind: "off" | "indefinite" | "duration" | "until";
  seconds?: number;
  untilEpoch?: number;
  label: string;
}

export const DURATION_PRESETS = [
  { label: "15 Minutes", shortLabel: "15m", seconds: 900 },
  { label: "30 Minutes", shortLabel: "30m", seconds: 1800 },
  { label: "1 Hour", shortLabel: "1h", seconds: 3600 },
  { label: "2 Hours", shortLabel: "2h", seconds: 7200 },
  { label: "4 Hours", shortLabel: "4h", seconds: 14400 },
  { label: "8 Hours", shortLabel: "8h", seconds: 28800 },
] as const;

export function formatDuration(totalSeconds: number): string {
  const clamped = Math.max(0, Math.floor(totalSeconds));
  if (clamped < 60) {
    return clamped === 0 ? "0m" : "< 1m";
  }
  let hours = Math.floor(clamped / 3600);
  let minutes = Math.ceil((clamped % 3600) / 60);
  if (minutes === 60) {
    hours += 1;
    minutes = 0;
  }
  if (hours > 0 && minutes > 0) return `${hours}h ${minutes}m`;
  if (hours > 0) return `${hours}h`;
  return `${minutes}m`;
}

export function formatClockTime(target: Date, now: Date = new Date()): string {
  const time = target.toLocaleTimeString([], { hour: "numeric", minute: "2-digit" });
  if (target.toDateString() === now.toDateString()) return time;

  const tomorrow = new Date(now);
  tomorrow.setDate(tomorrow.getDate() + 1);
  if (target.toDateString() === tomorrow.toDateString()) return `Tomorrow ${time}`;

  const day = target.toLocaleDateString([], { weekday: "short", month: "short", day: "numeric" });
  return `${day} ${time}`;
}

export function parseQuickInput(rawInput: string, now: Date = new Date()): ParsedQuickInput | null {
  let text = rawInput.trim().toLowerCase();
  if (!text) return null;

  if (/^(off|stop|sleep|disable|end)$/.test(text)) {
    return { explicitMode: "off", kind: "off", label: "Turn Off" };
  }

  let explicitMode: AwakeMode | undefined;
  const modeMatch = text.match(/^(on\s*\+|onplus|lid|clamshell|on)(?:\s+(.*))?$/);
  if (modeMatch?.[1]) {
    explicitMode = modeMatch[1].replace(/\s+/g, "") === "on" ? "on" : "on-plus";
    text = (modeMatch[2] ?? "").trim();
    if (!text) {
      return { explicitMode, kind: "indefinite", label: "Indefinitely" };
    }
  }

  const hadUntil = /^until\s+/.test(text);
  text = text.replace(/^(for|until)\s+/, "").trim();
  if (/^(indefinitely|indefinite|forever|inf|∞|always)$/.test(text)) {
    return { explicitMode, kind: "indefinite", label: "Indefinitely" };
  }

  const timeMatch = text.match(/^(\d{1,2})(?::(\d{2}))?\s*(am|pm)?$/);
  if (timeMatch?.[1] && (timeMatch[3] || timeMatch[2] !== undefined || hadUntil)) {
    let hour = Number(timeMatch[1]);
    const minute = timeMatch[2] ? Number(timeMatch[2]) : 0;
    if (timeMatch[3] === "pm" && hour < 12) hour += 12;
    if (timeMatch[3] === "am" && hour === 12) hour = 0;

    if (hour <= 23 && minute <= 59) {
      const target = new Date(now.getTime());
      target.setHours(hour, minute, 0, 0);
      const stepHours = timeMatch[3] || hour > 12 || timeMatch[1].startsWith("0") ? 24 : 12;
      while (target.getTime() <= now.getTime()) {
        target.setHours(target.getHours() + stepHours);
      }
      return {
        explicitMode,
        kind: "until",
        untilEpoch: Math.floor(target.getTime() / 1000),
        label: `Until ${formatClockTime(target, now)}`,
      };
    }
  }

  const decimalHours = text.match(/^(\d+(?:\.\d+)?)\s*(?:h|hr|hrs|hour|hours)$/);
  const compound = text.match(
    /^(?:(\d+)\s*(?:d|day|days))?\s*(?:(\d+)\s*(?:h|hr|hrs|hour|hours))?\s*(?:(\d+)\s*(?:m|min|mins|minute|minutes))?$/,
  );

  let seconds = 0;
  if (decimalHours?.[1]) {
    seconds = Math.round(Number(decimalHours[1]) * 3600);
  } else if (compound && (compound[1] || compound[2] || compound[3])) {
    seconds = Number(compound[1] ?? 0) * 86400 + Number(compound[2] ?? 0) * 3600 + Number(compound[3] ?? 0) * 60;
  }

  if (seconds >= 60 && seconds <= 7 * 86400) {
    return { explicitMode, kind: "duration", seconds, label: `For ${formatDuration(seconds)}` };
  }
  return null;
}
