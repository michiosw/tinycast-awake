# Awake

Keep your Mac awake from [Tinycast](https://tinycast.dev), even with the lid closed.

**[Download Awake for Mac (.zip)](https://github.com/michiosw/tinycast-awake/releases/latest/download/Awake-macOS-universal.zip)** · [Release notes](https://github.com/michiosw/tinycast-awake/releases/latest)

macOS 14 or later · Apple silicon and Intel · No build tools needed

## Install

1. Unzip `Awake-macOS-universal.zip`.
2. In Tinycast, go to **Settings → Extensions → Install → Add from folder…**
3. Select the extracted `Awake` folder.

<details>
<summary>Build from source instead</summary>

With Bun and Swift 6 installed, run this from the project folder:

```sh
bun install && bun run build
```

Follow steps 2 and 3 above, selecting `dist/` instead of `Awake`.

</details>

## Use

Open Awake in Tinycast and type:

- `on 45m` to keep your Mac and display awake for 45 minutes with the lid open.
- `on+ 2h` to keep a build or upload running for two hours with the lid closed. [One-time admin setup](ON-PLUS.md).
- `off` to stop early.

Instead of a timer, you can choose an app and Awake will stop when it quits.

**Never put an awake MacBook in a bag.**
