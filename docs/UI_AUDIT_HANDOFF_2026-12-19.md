# macOS 27 Liquid Glass UI Audit Handoff (2026-12-19)

## Completed Work (Merged & Pushed on `main`)

All 22 macOS 27 Liquid Glass design mockups and all 166 offscreen snapshots (light and dark appearances) were audited and updated across five commits on `main`:

- `3968682` — Full Liquid Glass alignment across design tokens, shared components, workspace chrome, sidebar, toolbar anchoring, in-place Global Search (`effectiveGlobalSearchPreviewTarget`), Pending popover, New menu popover, Menu Bar companion, Discovery, Poster Zoom, Institution & Air China member popover, Tracking list/detail/calendar/progress sheet, Wallet by-card/by-expiry/voucher credential sheet, AI Recognition, 5-step Onboarding, and unified 6-tab Settings (including `.merged` consumed-message outcomes).
- `644679a` — Upgraded full-window offscreen snapshots (`workspace-*` and `settings-*`) to capture real GPU-composited macOS 27 `NSToolbar`, `.searchable`, and vibrant Liquid Glass sidebars via an invisible behind-wallpaper `NSWindow` (`kCGDesktopWindowLevel - 1`, `.prohibited` activation policy), and updated the stale `cardApply` contract assertion in `native-preview/Tests/SyntheticWorkspaceContractTests.swift`.
- `e68cc31` — Added light/dark native-toolbar offscreen snapshots for the dedicated `开卡礼` (`workspace-card-apply`) space and extended official evidence warm-yellow highlighting to card-apply grant verbs.
- `c95202a` — Audited and fixed all remaining ~130 secondary sheets, modals, compact details, and empty states: synchronous `GeometryReader` compact detail layouts (`OfferDetailView`, `WalletDetailView`, `AdaptiveDetailLayout`), dark-mode `DRColor.popoverCard` elevation and full-bleed `.drOpaqueSheetSurface()` ordering across all secondary sheets, scrollable `TrackingReminderSheet`, capsule buttons and active Wallet filter pills, capsule institution/compact switchers, untracked-only `.glassProminent` Discovery CTA, fixed JSONL scope menu tags, cached library export preview, aligned remote backfill rows, and lock-screen/CI guard for native-toolbar offscreen snapshots.
- `266c765` — Reverted an unintended working-tree `MacEngineRuntime.swift` hunk from `c95202a` while preserving the parallel session's local working-tree edits intact on disk.

## Verified Results

- `swift test` (pre-`c95202a`, on unlocked Mac): all 254 core/step2 tests + all 166 light/dark offscreen snapshots (including native-toolbar baselines) passed.
- `xcodebuild test -project native-preview/DealRadarPreview.xcodeproj -scheme DealRadarPreviewTests`: 26/26 contract tests passed.
- `swift test --filter DealRadarMacUITests` (post-`c95202a`, on locked Mac): 20/20 UI & offscreen snapshot tests passed (all CPU-rendered secondary sheet/compact/component baselines updated and visually verified; native-toolbar window baselines preserved untouched by the lock-screen guard).
- `./scripts/build-app.sh Release` (at `e68cc31`): succeeded and signed `dist/Rewards Filter.app`.
- Temporary files cleaned: no preview app running and no `/tmp/rf-*` or `/tmp/dr-*` leftovers.

## Remaining Items & Blockers

1. **Refresh native-toolbar window baselines modified in `c95202a`** (`workspace-favorites-*`, `workspace-wallet-empty-*`, `settings-consumed-jsonl-*`, `settings-export-*-preview-*`, `settings-sources-remote-backfill-*`).
   - **Blocker:** The Mac desktop session is currently screen-locked (`CGSSessionScreenIsLocked = 1`), so WindowServer blocks `screencapture -l` for native-toolbar offscreen captures.
2. **Rebuild & sign `dist/Rewards Filter.app` after `c95202a`/`266c765`** (and optionally run a live foreground interactive / XCUITest pass).
   - **Blockers:** Screen lock prevents foreground UI interaction; additionally, a parallel session has uncommitted edits in `Sources/DealRadarAI/`, `Sources/DealRadarCore/`, `Sources/DealRadarMacEngine/`, `Sources/DealRadarMacUI/Runtime/MacEngineRuntime.swift`, and `Tests/DealRadarStep2Tests/` in this working tree, so rebuilding the Release app from clean `main` should wait until those changes are committed or tested in a clean worktree.

## How the Next Session Should Resume

Once the Mac is unlocked (and working-tree changes from the parallel AI/Engine task are settled or isolated):

```bash
# 1. Re-record native-toolbar window snapshots affected by c95202a
DEALRADAR_RECORD_SNAPSHOTS=1 DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer" \
  swift test --filter OffscreenSnapshotTests/testLightSnapshots
DEALRADAR_RECORD_SNAPSHOTS=1 DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer" \
  swift test --filter OffscreenSnapshotTests/testDarkSnapshots

# 2. Run the full Swift test suite and preview contract tests
DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer" swift test

# 3. Rebuild and sign the latest Release app bundle
./scripts/build-app.sh Release
```
