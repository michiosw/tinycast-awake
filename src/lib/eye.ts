import type { MenuIcon } from "./state";

export const OPEN = 8;
export const FRAME_MS = 25;

export function eyeFrame(icon: MenuIcon, step = icon === "off" ? 0 : OPEN) {
  return { icon, step };
}

export function nextEyeFrame(frame: ReturnType<typeof eyeFrame>, target: MenuIcon) {
  const destination = target === "off" ? 0 : OPEN;
  const step = frame.step + Math.sign(destination - frame.step);
  return eyeFrame(target === "off" && step > 0 ? frame.icon : target, step);
}

export function eyeSource({ icon, step }: ReturnType<typeof eyeFrame>): string {
  return step === 0 ? "eye-off.svg" : `eye-${icon}-${step}.svg`;
}
