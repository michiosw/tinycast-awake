# Awake

Keep your Mac awake from [Tinycast](https://tinycast.dev), even with the lid closed.

- `on 45m` keeps your Mac and display awake with the lid open.
- `on+ 2h` lets a build or upload finish with the lid closed. [One-time admin setup](ON-PLUS.md).
- `off` ends the session. You can also stop automatically when an app quits.

**Never put an awake MacBook in a bag.**

## Install

From the project folder, with Bun and Swift 6:

```sh
bun install && bun run build
```

In Tinycast, go to **Settings → Extensions → Install → Add from folder…** and select `dist/`.
