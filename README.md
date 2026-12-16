<img src="Support/AppIcon.png" width="128" alt="Sift app icon">

# Sift

A native macOS storage analyzer and cleaner. Free, local, no telemetry.

## Run

```bash
swift run Sift                      # dev run (Full Disk Access then belongs to your terminal)
./scripts/bundle.sh && open build/Sift.app
swift run -c release sift-scan ~    # command-line scan / benchmark
# flags: --dev  --apps  --dups  --watch=SECONDS  --top=N  --threads=N
swift test
```

Open `Package.swift` in Xcode to work on it there.

**Full Disk Access:** System Settings → Privacy & Security → Full Disk Access → add `build/Sift.app`.
`bundle.sh` signs with your Apple Development certificate when one is installed, so the grant
survives rebuilds. Without one the build is ad-hoc signed and macOS forgets the grant each time.

## Layout

| Path | What |
|---|---|
| `Sources/SiftCore` | Scanner engine (`getattrlistbulk`, parallel), categories, volume info. No UI. |
| `Sources/Sift` | SwiftUI app. |
| `Sources/sift-scan` | CLI for benchmarking against `du`. |
| `Tests/SiftCoreTests` | Swift Testing suite for the engine. |

## Build phases

1. **Scanner core** ✅ engine, tests, `sift-scan` CLI
2. **Guided home screen** ✅ Full Disk Access onboarding, disk card, categories and folders as pushed screens, largest files
3. **Developer deep dive** ✅ Xcode, simulators, Android SDK and emulators, Gradle, node_modules, project build folders, package caches, Docker, editors; Regenerable / Review / Careful labels; selection and review sheet
4. **Cleanup** ✅ move to Trash with Put Back and Delete from Trash, tool-owned removal (simctl, docker), path safety checks, undo log in Application Support, confirmation only for Careful or non-undoable items; tick folders or files on any category or folder screen (Select All on Caches) to move them to the Trash
5. **More tools** ✅ duplicates (size → partial hash → SHA-256, APFS clones count as free, projects and databases skipped), app uninstaller with leftovers and leftovers of removed apps, menu bar panel and Settings, incremental Rescan via FSEvents (~2 s instead of ~30 s)

## License

MIT. See [LICENSE](LICENSE). The app icon is drawn by `scripts/make-icon.swift`; rerun it to regenerate `Support/AppIcon.png`.
