# Rewards Filter Native UI Integration Preview (`native-preview/`)

Isolated SwiftUI Mac and iPhone preview shells wired to a shared, stable read/write contract (`RewardsWorkspaceContract`) using `DealRadarCore` domain types and strictly synthetic in-memory fixtures.

## Scope

- **Discovery-first three spaces** (`发现` / `跟踪` / `卡包`) on both macOS (`NavigationSplitView`) and iOS (`TabView` + per-tab `NavigationStack`).
- **Working tracked actions**: instant Track toggle (defaulting reminders off, newest-added first) and in-place manual occurrence confirmation (`记录本期报名`) keyed by `DealRadarCore.OccurrenceIdentity` (`stableID`, `kind`, `slotKey`) with stale-state protection and `ActionEventIdentity` pending IDs.
- **Mac-only synthetic receipt confirmation**: resolves both a shared-pool usage receipt (`−0.5 点` onto the two-card shared lounge pool) and an ambiguous enrollment receipt (`冬日加赠 · 餐饮挑战 / 出行挑战`) inside Mac's Pending popover; excluded from iPhone's Pending badge and actions.
- **Unified Wallet & targeted undo**: repeats shared pools under every linked card while counting once via `BalanceCalculator.deduplicatedTotalBalance`, keeps empty cards inline, groups unlinked entitlements under `独立权益`, and supports field-/entry-scoped undo (soft-deleting only the specific `EntitlementLogEntry.id` or reverting only the targeted voucher without clobbering peer actions).

## Non-Goals & Limitations

- Strictly synthetic, in-memory data only; no GRDB persistence, CloudKit sync, local AI inference, SMS/WeChat ingestion, Keychain, or network calls.
- Code signing and device deployment are intentionally disabled (`CODE_SIGNING_ALLOWED=NO`).
- The XcodeGen project depends on the local `DealRadarCore` product only. Both apps use `CalendarPlanner` for occurrence identity and `PendingActionPlanner` for dated actions. The preview writes stay in a synthetic, disposable store.

## Local Validation Commands

Generate the isolated Xcode project with XcodeGen and run builds/tests against a temporary derived data directory:

```bash
xcodegen generate --spec native-preview/project.yml --project native-preview

DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild test \
  -project native-preview/DealRadarPreview.xcodeproj \
  -scheme DealRadarPreviewTests \
  -destination 'platform=macOS' \
  -derivedDataPath /tmp/dr-preview-derived \
  -clonedSourcePackagesDirPath /tmp/dr-preview-spm \
  CODE_SIGNING_ALLOWED=NO

DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild build \
  -project native-preview/DealRadarPreview.xcodeproj \
  -scheme DealRadarMacPreview \
  -destination 'platform=macOS' \
  -derivedDataPath /tmp/dr-preview-derived \
  -clonedSourcePackagesDirPath /tmp/dr-preview-spm \
  CODE_SIGNING_ALLOWED=NO

DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild build \
  -project native-preview/DealRadarPreview.xcodeproj \
  -scheme DealRadarIOSPreview \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath /tmp/dr-preview-derived \
  -clonedSourcePackagesDirPath /tmp/dr-preview-spm \
  CODE_SIGNING_ALLOWED=NO
```
