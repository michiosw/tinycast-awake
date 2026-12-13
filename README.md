# Awake

Keep your Mac awake from [Tinycast](https://tinycast.dev), even with the lid closed.

**[Download Awake for Mac (.zip)](https://github.com/michiosw/tinycast-awake/releases/latest/download/Awake-macOS-universal.zip)** · [Release notes](https://github.com/michiosw/tinycast-awake/releases/latest)

macOS 14+ · Apple silicon and Intel · Signed and notarized

![Awake command demo: on 45m, on+ 2h, then off](docs/awake.gif)

## Install

1. Unzip the download. If you're updating, stop Awake first.
2. In Tinycast, go to **Settings → Extensions → Install → Add from folder…**
3. Select the `Awake` folder, not the ZIP.

## Use

Open **Awake** in Tinycast and type:

- `on 45m` keeps your Mac and display awake with the lid open.
- `on+ 2h` keeps a build or upload running with the lid closed. [One-time admin setup](ON-PLUS.md).
- `off` lets your Mac sleep normally again.

You can also pick an app instead of a timer. Awake stops when the app quits.

**Never put an awake MacBook in a bag.**

[Build from source](scripts/README.md)
