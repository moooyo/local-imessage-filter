# DealRadar (Local iMessage Filter)

DealRadar is the Swift project for **Rewards Filter**, a personal offer discovery, campaign tracking and benefits app for Mac with an optional iPhone companion.

Start with the [product requirements](docs/PRD.md), [decision register](docs/product/Decisions.md) and [acceptance scenarios](docs/product/Acceptance.md). These describe the target product, not a list of features already shipped. The existing build still contains earlier workflows.

Two documents define the target architecture:

- [Application architecture](docs/ARCHITECTURE.md) — device roles, local storage, business rules, workspaces, planning, notifications, CloudKit sync and integrity.
- [AI recognition pipeline](docs/AI_ARCHITECTURE.md) — source context, discovery, matching, structured fact extraction, visual QR posters, on-demand summaries and evaluation.

Start implementation from their [shared handoff](docs/ARCHITECTURE.md#5-mac-acquisition-ai-pipeline--account-refresh). Earlier engineering studies are background material, not additional pipeline stages.

## Interactive design reference

Open [the dual-device prototype](docs/design/index.html) locally in a browser. No server, model, login or real user data is required. See [the walkthrough and limitations](docs/design/README.md) and [Step 4 design brief](docs/STEP4_UI_DESIGN_BRIEF.md). Discovery, Tracking and the unified Wallet are the only primary destinations. The pending panel summarizes upcoming actions without replacing the current workspace.

## Development baseline

Target macOS and iOS 26+ with Xcode 26+ and Swift 6.2+. The Mac target uses local oMLX with `Qwen3.5-4B-8bit`. Automatic Messages monitoring requires Full Disk Access on the Mac; manual use does not. Phone actions and search must work without an online Mac.

[Package.swift](Package.swift) currently exports three library products:

- [DealRadarCore](Sources/DealRadarCore) — domain, GRDB persistence, eligibility, offline search, reminders and CloudKit.
- [DealRadarAI](Sources/DealRadarAI) — recognition contracts, model transport and visual analysis for the Mac.
- [DealRadarMacEngine](Sources/DealRadarMacEngine) — Mac input adapters, processing orchestration and account services.

Build and test the Swift package on a Mac with the full Xcode developer directory selected:

```bash
swift build
swift test
```

These commands do not build either native app. The [isolated SwiftUI preview](native-preview/README.md) includes Mac and iPhone targets backed only by synthetic data. It exercises the UI contract, not a signed CloudKit deployment. Use fresh, disposable libraries for kernel tests: the unreleased clean schema has changed, with no legacy migration. Step 4 still requires a production Mac executable and replacement of stale dependencies in the [iOS project](ios/project.yml).

Do not treat older app packaging scripts, old iOS screens or snapshot-related kernel tests as release evidence. The target scope excludes built-in backup and whole-library restore. Code and tests for retired behavior may still exist until the implementation is reconciled.

## Archived historical designs

These earlier engineering studies are archived under `docs/archive/` for historical reference only. Where they differ from the [current PRD](docs/PRD.md) and [v1 architecture](docs/ARCHITECTURE.md), the active v1 documents govern.

- [AI Pipeline V2 Architecture](docs/archive/ai-pipeline-v2.md)
- [Product Requirements & Technical Architecture (v0.2)](docs/archive/PRD_AND_ARCHITECTURE.md)
- [UI Design Specification (MVP v0.1)](docs/archive/UI_DESIGN_SPEC.md)
- [AI Offline Evaluation Harness Design](docs/archive/AI_EVAL_HARNESS_DESIGN.md)
- [Sync & Storage Refactor Design](docs/archive/SYNC_AND_STORAGE_REFACTOR_DESIGN.md)
- [Transaction Auto-Progress Design](docs/archive/TRANSACTION_AUTO_PROGRESS_DESIGN.md)
