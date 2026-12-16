# Rewards Filter Native UI Integration Preview (`native-preview/`)

Isolated SwiftUI Mac and iPhone preview shells wired to a shared, stable read/write contract (`RewardsWorkspaceContract`) backed by real `DealRadarCore` commands running against a strictly synthetic, disposable `DatabaseContainer(inMemory: true)`.

## Scope

- **Discovery-first three spaces** (`发现` / `跟踪` / `卡包`) on both macOS (`NavigationSplitView`) and iOS (`TabView` + per-tab `NavigationStack`), filtering and searching via `OfferVisibility` and `LocalSearchEngine`.
- **Working tracked actions**: instant Track toggle (`WalletRepository.enableTrackingAndReminders` / `stopTracking`, defaulting reminders off, newest-added first via `trackedAt`) and in-place manual occurrence confirmation (`记录本期报名`) via `WalletRepository.changeOccurrence` keyed by `DealRadarCore.OccurrenceIdentity` (`stableID`, `kind`, `slotKey`) with stale-state protection and `ActionEventIdentity` pending IDs.
- **Mac-only synthetic receipt confirmation**: resolves shared-pool usage receipts (`−0.5 点` onto the two-card shared lounge pool) via real `SourceRepository.receipts` (`ReceiptConfirmationService`), and ambiguous enrollment receipts (`冬日加赠 · 餐饮挑战 / 出行挑战`) via atomic `SourceRepository.confirmPendingEnrollment` and scoped `undoPendingEnrollment` (no automatic card selection among multiple matches). The Mac review panel allows period, holding and occurrence selection. Progress and award choices use `confirmPendingCampaignFact` without manufacturing an enrollment. Ignoring a campaign fact uses a versioned, workspace-scoped undo. Progress snapshots do not inflate the action badge. Mac receipt confirmations are excluded from iPhone's Pending badge and actions.
- **Unified Wallet & targeted undo**: repeats shared pools under every linked card while counting once via `BalanceCalculator.deduplicatedTotalBalance`, keeps empty cards inline, groups unlinked entitlements under `独立权益`, and executes deductions, voucher usage, and targeted undo through `WalletRepository.recordEntitlementUse` and `softDeleteEntitlementLog` without clobbering peer actions.

- **Review boundaries**: a remaining balance is a checkpoint, not a deduction. The Mac panel refreshes eligible pools, can verify a signup cycle while binding a receipt, and lets the user select among existing vouchers with the same code. This is distinct from pairing codes to anonymous units after use: pairing happens in Wallet detail on either device, without a new receipt task or a redeemable QR image before confirmation.

## Non-Goals & Limitations

- Strictly synthetic, in-memory SQLite (`DatabaseContainer(inMemory: true)`) only; never touches the user's on-disk library, CloudKit sync, local AI inference, SMS/WeChat ingestion, Keychain, or network endpoints.
- Code signing and device deployment are intentionally disabled (`CODE_SIGNING_ALLOWED=NO`).
- The XcodeGen project depends on the local `DealRadarCore` product only. `SyntheticWorkspaceStore` stays a thin UI adapter and read projection over real `DealRadarCore` repositories, `OfferVisibility`, `LocalSearchEngine`, `CalendarPlanner`, and `PendingActionPlanner`, never a second business-rules kernel.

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
