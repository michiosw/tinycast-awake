#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIST="$ROOT/dist"

echo "==> Building universal Swift 6 awake-daemon (arm64 + x86_64)..."
(
  cd "$ROOT/swift"
  swift build -c release --product awake-daemon --arch arm64 --arch x86_64
)
DAEMON_BIN="$(cd "$ROOT/swift" && swift build -c release --product awake-daemon --arch arm64 --arch x86_64 --show-bin-path)/awake-daemon"

echo "==> Bundling Tinycast extension commands..."
rm -rf "$DIST"
mkdir -p "$DIST/assets"

bun build "$ROOT/src/awake.tsx" "$ROOT/src/toggle.tsx" "$ROOT/src/menu-bar.tsx" \
  --outdir "$DIST" \
  --target=node \
  --format=cjs \
  --minify \
  --external=@raycast/api \
  --external=react \
  --external=react/jsx-runtime \
  --external=react/jsx-dev-runtime

# Content-hash icon.png so Tinycast's path-keyed IconCache updates on reinstall.
ICON="icon-$(shasum -a 256 "$ROOT/assets/icon.png" | cut -c1-8).png"
cp "$ROOT/assets/icon.png" "$DIST/assets/$ICON"
bun "$ROOT/scripts/menu-icons.ts" "$DIST/assets"
cp "$DAEMON_BIN" "$DIST/assets/"
chmod 0755 "$DIST/assets/awake-daemon"

bun - "$ROOT/package.json" "$ICON" "$DIST/package.json" <<'EOF'
const [srcPath, iconName, outPath] = process.argv.slice(2);
const manifest = await Bun.file(srcPath!).json();
delete manifest.$schema;
delete manifest.devDependencies;
delete manifest.scripts;
manifest.icon = iconName;
await Bun.write(outPath!, `${JSON.stringify(manifest, null, 2)}\n`);
EOF

echo "Built $DIST ($ICON, $(file -b "$DIST/assets/awake-daemon"))"
