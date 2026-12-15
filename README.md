# Phototron

A Mac app for keeping a big Apple Photos / iCloud library lean, a few minutes a day.
It browses your library like Photos does, and helps you find what's worth deleting:
near-duplicate shots, weak photos, screenshots, screen recordings, huge videos,
copies of the same video and accidental short clips.

Nothing is ever deleted until you empty Phototron's trash, behind a macOS confirmation,
and deleted items then sit in Photos' Recently Deleted for 30 days.

## Features

- **Library** in a Photos-style grid, with combinable filters: type, month or year,
  place or trip (detected from where photos were taken), and reviewed status.
- **Clean-up batches**: Similar shots, Low quality, Screenshots, Large videos,
  Duplicate videos, Short clips and Screen recordings, or a mixed Daily sweep.
- **Scored picks** for similar shots, on-device (sharpness, faces, exposure, framing),
  with a confidence figure, and learning from the picks you override.
- **Ask Claude** (optional, with your own Anthropic API key) for a second opinion on a group.
- **Familiar faces**: teach it the people you care about, so shots of them score higher.
  Face data stays on your Mac.
- **Full-screen viewer** with synced zoom, side-by-side compare, video playback and
  Photos-style gestures.
- **Decide later**, a daily reminder, and saved progress for every batch.

## Requirements

- macOS 26 or later
- Xcode 26 (to build)
- Apple silicon by default; `bash package.sh universal` also builds for Intel

## Build and run

```sh
bash build.sh
```

This builds the app, installs it in Applications and opens it. The first build makes a
private signing certificate in your login keychain, so macOS remembers the app's
permissions across rebuilds.

Optional settings live in `local.env` (see `local.env.example`).

## Share a test build

```sh
bash package.sh
```

This writes `dist/Phototron-<version>.zip`.

- **Without an Apple Developer account**, testers have to allow the app once:
  open it, then go to System Settings → Privacy & Security and click **Open Anyway**.
- **With one** ($99 a year), set `DEVELOPER_ID` and `NOTARY_PROFILE` in `local.env`.
  The script then signs the app for distribution and has Apple notarize it, so the zip
  opens normally on anyone's Mac. Create the notary profile once with:

  ```sh
  xcrun notarytool store-credentials phototron-notary --apple-id you@example.com --team-id TEAMID
  ```

## Privacy

- Your library is read through Apple's Photos framework and never leaves your Mac,
  except the downsized photos of a group you explicitly send to Claude.
- The Claude API key is kept in the macOS Keychain.
- Decisions, scores and learned face data are stored in
  `~/Library/Application Support/Phototron`.

## Licence

MIT. See [LICENSE](LICENSE).
