# Build from source

On macOS with Bun and Swift 6 installed, run from the repository root:

```sh
bun install --frozen-lockfile
bun run check
bun run build
```

Follow the [install steps](../README.md#install), selecting `dist/` instead of `Awake`.

## Signed releases

Start with a clean checkout, `jq`, Xcode's `notarytool`, and one valid Developer ID Application identity for your team. Store the notarization credentials in Keychain once:

```sh
export APPLE_TEAM_ID=YOUR_TEAM_ID
xcrun notarytool store-credentials awake-notary --apple-id you@example.com --team-id "$APPLE_TEAM_ID"
```

With `APPLE_TEAM_ID` set, run `bun run release`. Set `NOTARY_PROFILE` if your Keychain profile has a different name.

The script tests and builds `HEAD` in isolation, signs the universal helper, submits the ZIP to Apple, and verifies notarization. Failed submissions leave diagnostics in `release/notary.*/`.

On success, publish only `Awake-macOS-universal.zip` and `SHA256SUMS` from `release/<commit>/`. The JSON logs are for local review. The script does not publish to GitHub or overwrite a previous release.
