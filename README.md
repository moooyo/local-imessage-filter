# DealRadar (Local iMessage Filter)

DealRadar is the Swift project for **Rewards Filter**, a single-Mac local personal offer discovery, campaign tracking and benefits app. (The earlier iOS companion app and CloudKit sync layer were retired on 2026-12-17 in favor of a pure single-Mac local architecture.)

Start with the [product requirements](docs/PRD.md), [decision register](docs/product/Decisions.md) and [acceptance scenarios](docs/product/Acceptance.md). These describe the target product, not a list of features already shipped.

Two documents define the target architecture:

- [Application architecture](docs/ARCHITECTURE.md) — local storage, business rules, workspaces, planning, notifications and data integrity.
- [AI recognition pipeline](docs/AI_ARCHITECTURE.md) — source context, discovery, matching, structured fact extraction, visual QR posters, on-demand summaries and evaluation.

Start implementation from their [shared handoff](docs/ARCHITECTURE.md#5-mac-acquisition-ai-pipeline--account-refresh). Earlier engineering studies are background material, not additional pipeline stages.

## Interactive design reference

Open [the interactive design prototype](docs/design/index.html) locally in a browser. No server, model, login or real user data is required. See [the walkthrough and limitations](docs/design/README.md) and [Step 4 design brief](docs/STEP4_UI_DESIGN_BRIEF.md). Discovery, Tracking and the unified Wallet are the only primary destinations. The pending panel summarizes upcoming actions without replacing the current workspace.

## Development baseline

Target macOS 26+ with Xcode 26+ and Swift 6.2+. Ongoing recognition uses local oMLX in a compact hybrid setup: `d3-flash-oQ4e` (`/v1/decisions`) for gating, candidate matching, and link safety paired with `Qwen3.5-4B-8bit` for open-ended extraction, poster vision, and summaries (with an optional temporary remote OpenAI-compatible HTTP endpoint for the one-time initial full history scan). Automatic Messages monitoring requires Full Disk Access on the Mac; manual use does not.

[Package.swift](Package.swift) exports four library products:

- [DealRadarCore](Sources/DealRadarCore) — domain, local GRDB SQLite persistence, eligibility, offline search, reminders and local notification reconciliation.
- [DealRadarAI](Sources/DealRadarAI) — recognition contracts, model transport and visual analysis.
- [DealRadarMacEngine](Sources/DealRadarMacEngine) — Mac input adapters, processing orchestration and airline account services.
- [DealRadarMacUI](Sources/DealRadarMacUI) — production macOS SwiftUI workspace, observable `WorkspaceStore`, and `MacEngineRuntime` binding (`MessagesAdapter`, `WxDBAdapter`, `OMLXClient`, `PipelineOrchestrator`, `NotificationReconciler`, native `NSSavePanel` exports).

Build and test the Swift package on a Mac with the full Xcode developer directory selected:

```bash
swift build
swift test
```

Run only the [offscreen Mac snapshots](Tests/DealRadarMacUITests/Snapshots) with `swift test --filter OffscreenSnapshotTests`. The suite covers 106 representative states (212 light and dark images), including compact detail in Discovery, Tracking, and Wallet:

- Workspace: Discovery, Favorites, institution scope, Tracking, Calendar, Wallet by card and expiry, Global Search and empty states, warning banner, the creation popover, onboarding, the menu bar companion, and undo.
- Activity and tracking: detail, filters, qualification, editing, notes, AI summary, merge and split, poster zoom, entry actions and QR content, multiple tracking slots, progress, and reminders.
- Wallet and airline: vouchers and credentials, shared balances and ledger, calibration, delivery confirmation, holding profiles, member summary and validity, and stale account status.
- Intake and administration: manual creation, AI recognition and its outcome states, Pending and both receipt review flows, all Settings tabs, error editing, export previews, and date-range reanalysis.

Tests use synthetic data and offscreen AppKit hosts. Settings uses an unordered window to lay out the native controls without showing anything on the desktop. No screen recording or production library access is needed. The references are compared pixel-for-pixel on macOS 27.3 and 27.4. Other versions still run rendering smoke tests, since system fonts and SwiftUI rendering can change between releases. A mismatch prints the actual PNG path in the temporary directory.

For intentional UI changes, regenerate on a supported snapshot OS with `DEALRADAR_RECORD_SNAPSHOTS=1 swift test --filter OffscreenSnapshotTests`, review the PNG changes, and rerun without the flag. Offscreen snapshots check the app-owned content, not window chrome or interactions. Run the separate [native XCTest suite](native-preview/README.md#native-interaction-tests) in an unlocked macOS session to exercise keyboard routing and selected sheet and popover flows.

Generate and build the production macOS app ([macOS/project.yml](macOS/project.yml), bundle ID `dev.moooyo.rewardsfilter`, including `MenuBarExtra`):

```bash
cd macOS && xcodegen generate && xcodebuild build -project DealRadar.xcodeproj -scheme DealRadar -destination 'platform=macOS'
```

The [isolated macOS SwiftUI preview](native-preview/README.md) reuses `DealRadarMacUI` against synthetic in-memory fixtures to exercise `RewardsWorkspaceContract` without touching your local SQLite library. Use fresh, disposable libraries for kernel tests: the unreleased clean schema (`v1_mac_local`) has no legacy migration.

The production and preview Xcode targets compile the shared [Icon Composer document](assets/AppIcon.icon). Use the Xcode build above to validate the production app and its icon; older packaging scripts are not release evidence. The kernel has no built-in library backup or full restore. Per-item 30-day trash and targeted undo remain independent.

## Archived historical designs

These earlier engineering studies are archived under `docs/archive/` for historical reference only. Where they differ from the [current PRD](docs/PRD.md) and [v1 architecture](docs/ARCHITECTURE.md), the active v1 documents govern.

- [AI Pipeline V2 Architecture](docs/archive/ai-pipeline-v2.md)
- [Product Requirements & Technical Architecture (v0.2)](docs/archive/PRD_AND_ARCHITECTURE.md)
- [UI Design Specification (MVP v0.1)](docs/archive/UI_DESIGN_SPEC.md)
- [AI Offline Evaluation Harness Design](docs/archive/AI_EVAL_HARNESS_DESIGN.md)
- [Sync & Storage Refactor Design](docs/archive/SYNC_AND_STORAGE_REFACTOR_DESIGN.md)
- [Transaction Auto-Progress Design](docs/archive/TRANSACTION_AUTO_PROGRESS_DESIGN.md)
