#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
if [[ ! ${APPLE_TEAM_ID:-} =~ ^[A-Z0-9]{10}$ ]]; then
  echo 'Set APPLE_TEAM_ID to your personal Apple Developer team ID.' >&2
  exit 1
fi

COMMIT="$(git rev-parse HEAD)"
OUTPUT="$PWD/release/$COMMIT"
CHANGES="$(git status --porcelain)"
if [[ -n $CHANGES || -e $OUTPUT ]]; then
  echo 'Use a clean checkout and a fresh release directory for this commit.' >&2
  exit 1
fi

for tool in bun jq swift xcrun; do
  command -v "$tool" >/dev/null || { echo "Missing release tool: $tool" >&2; exit 1; }
done
xcrun --find notarytool >/dev/null

IDENTITY="$(/usr/bin/security find-identity -v -p codesigning | awk -v team="$APPLE_TEAM_ID" '
  /"Developer ID Application: / && index($0, "(" team ")\"") { print $2 }
')"
if [[ ! $IDENTITY =~ ^[A-Fa-f0-9]{40}$ ]]; then
  echo "Expected one valid Developer ID Application certificate with a private key for $APPLE_TEAM_ID." >&2
  exit 1
fi

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/awake-release.XXXXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
mkdir "$STAGE/source"
git archive "$COMMIT" | tar -x -C "$STAGE/source"
cd "$STAGE/source"
bun install --frozen-lockfile
bun run check
bun run build
mv dist "$STAGE/Awake"
cp LICENSE ON-PLUS.md "$STAGE/Awake/"

cd "$STAGE"
DAEMON=Awake/assets/awake-daemon
ZIP=Awake-macOS-universal.zip
PROFILE="${NOTARY_PROFILE:-awake-notary}"
/usr/bin/lipo "$DAEMON" -verify_arch arm64
/usr/bin/lipo "$DAEMON" -verify_arch x86_64
/usr/bin/codesign --force --sign "$IDENTITY" --options runtime --timestamp \
  --identifier io.github.michiosw.tinycast-awake.daemon "$DAEMON"
/usr/bin/codesign --verify --strict --all-architectures "$DAEMON"
/usr/bin/ditto -c -k --keepParent --norsrc Awake "$ZIP"

mkdir -p "$(dirname "$OUTPUT")"
LOGS="$(mktemp -d "$(dirname "$OUTPUT")/notary.XXXXXXXX")"
echo "Notarization diagnostics: $LOGS"
xcrun notarytool submit "$ZIP" --keychain-profile "$PROFILE" --wait --output-format json | tee "$LOGS/submission.json"
SUBMISSION="$(jq -er '.id' "$LOGS/submission.json")"
xcrun notarytool log "$SUBMISSION" --keychain-profile "$PROFILE" "$LOGS/notary-log.json"
jq '.issues' "$LOGS/notary-log.json"
jq -e '.status == "Accepted"' "$LOGS/submission.json" >/dev/null
/usr/bin/codesign --verify --strict --all-architectures --check-notarization "$DAEMON"

shasum -a 256 "$ZIP" | tee SHA256SUMS
mkdir "$OUTPUT"
mv "$LOGS"/*.json SHA256SUMS "$OUTPUT/"
rmdir "$LOGS"
mv "$ZIP" "$OUTPUT/"
echo "Notarized release: $OUTPUT/$ZIP"
