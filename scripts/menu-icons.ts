import { join } from "node:path";
import { eyeFrame, eyeSource, OPEN } from "../src/lib/eye";

const directory = process.argv[2];
if (!directory) throw new Error("Expected an output directory");

const symbols = {
  on: '<circle cx="9" cy="9" r="2.55" fill="black" stroke="none"/>',
  "on-plus": '<path d="M6.7 9h4.6M9 6.7v4.6"/>',
  paused: '<path d="M7.5 7v4M10.5 7v4"/>',
};

function renderEye(step: number, symbol: string) {
  const progress = (1 - Math.cos(Math.PI * step / OPEN)) / 2;
  const blend = (closed: number, open: number) => +(closed + (open - closed) * progress).toFixed(2);
  const corner = blend(6.5, 9);
  const lid = (control: number) => `M1.5 ${corner}C5 ${control} 13 ${control} 16.5 ${corner}`;
  const upper = lid(blend(12, 2));
  const lower = lid(blend(12, 16));
  const lashes = Math.max(0, 1 - 4 * progress);
  const center = blend(10.6, 9);
  return `<svg xmlns="http://www.w3.org/2000/svg" width="18" height="18" viewBox="0 0 18 18" fill="none" stroke="black" stroke-width="1.65" stroke-linecap="round">
  <path d="${upper}${step ? lower : ""}"/>
  ${lashes ? `<path d="M4 8.7l${-1.6 * lashes} ${1.9 * lashes}M9 10.6v${2.5 * lashes}M14 8.7l${1.6 * lashes} ${1.9 * lashes}"/>` : ""}
  ${step ? `<g transform="translate(0 ${center}) scale(1 ${progress.toFixed(3)}) translate(0 -9)">${symbol}</g>` : ""}
</svg>`;
}

await Bun.write(join(directory, eyeSource(eyeFrame("off"))), renderEye(0, ""));
for (const icon of Object.keys(symbols) as (keyof typeof symbols)[]) {
  for (let step = 1; step <= OPEN; step++) {
    await Bun.write(join(directory, eyeSource(eyeFrame(icon, step))), renderEye(step, symbols[icon]));
  }
}
