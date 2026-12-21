# CLAUDE.md

Working notes for AI assistants. Phototron is a macOS 26 (Apple silicon) SwiftUI app for cleaning up an Apple Photos / iCloud library. `README.md` is the user-facing spec.

## Build and run

Swift Package, no Xcode project (`.xcodeproj` is gitignored; don't add one).

```bash
swift build                # compile check only
bash build.sh              # build, sign, install to /Applications, relaunch
bash package.sh            # shareable zip in dist/ (add `universal` for Intel too)
bash auto-build.sh         # optional: rebuild + relaunch whenever .rebuild is touched (`off` to stop)
```

- `scripts/common.sh` holds the shared `compile` / `assemble` steps; build output goes to `build.log`, packaging to `package.log`. Read those when a build fails.
- The version is `CFBundleShortVersionString` in `Info.plist`.
- `build.sh` signs with a local certificate so Photos permission survives rebuilds. Keep `BUNDLE_ID` stable (`local.env`), or macOS treats it as a new app and the Keychain API key is lost.
- `local.env` (gitignored, see `local.env.example`) holds optional signing and notarization settings.
- Swift 6.2 tools, Swift 5 language mode (`Package.swift`).

## Code map (`Sources/Phototron/`)

- `PhototronApp.swift`: app entry and windows.
- `AppState.swift`: the central `AppState` (all app state and actions), plus `LibraryWatcher` (Photos change observer), `Reminder` (daily notification), `DevLog`, `WindowOpener`.
- `Models.swift`: `Tuning` (thresholds), `CardKind`, `Scope`, `ReviewCard`, `Persisted` (what's saved to disk), `SizeCache`, `MediaTags`.
- `Scanner.swift`: finds clean-up candidates (similar shots, screenshots, large / duplicate videos, short clips, screen recordings).
- `Judge.swift`: on-device scoring (`Judge`: sharpness, faces, exposure, framing), `ClaudeJudge` (optional second opinion via the Messages API, model from `AppState.claudeModel`), `Keychain` for the API key, `PeopleStore` (familiar faces), `SessionStore` (saved batch progress), image loading and caching.
- `Library.swift`: the Photos-style grid, filters (`LibraryFilter`, `LibraryQuery`), place picker.
- `Collections.swift`: groups the library by year / month / day and by place or trip.
- `Views.swift`: review cards, viewer, compare and the rest of the UI.
- `Keys.swift`: arrow keys go through one monitor (`ArrowRouter`); route new key handling there, not via extra monitors.
- `Survey.swift`: library survey and stats.

## House rules

- **Nothing is deleted without the user.** Items go to Phototron's own trash; emptying it goes through the macOS confirmation and lands in Photos' Recently Deleted. Never add a path that deletes directly.
- **Privacy.** The library never leaves the Mac except downsized photos of a group the user explicitly sends to Claude. Face data and decisions stay in `~/Library/Application Support/Phototron`. The API key lives only in the Keychain.
- **Never ignore a click silently.** If an action can't happen, say why in the UI.
- Commit messages are short, plain sentences in the imperative ("Route arrow keys through one key monitor").
