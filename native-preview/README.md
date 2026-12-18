# Rewards Filter Native UI Integration Preview (`native-preview/`)

Isolated macOS SwiftUI preview shell wired to a stable read/write contract (`RewardsWorkspaceContract`) backed by real `DealRadarCore` commands running against a strictly synthetic, disposable `DatabaseContainer(inMemory: true)`.

## Scope

- **Discovery-first three spaces** (`发现` / `跟踪` / `卡包`) on macOS (`NavigationSplitView`), filtering and searching via `OfferVisibility` and `LocalSearchEngine`.
- **Working tracked actions**: instant Track toggle (`WalletRepository.enableTrackingAndReminders` / `stopTracking`, defaulting reminders off, newest-added first via `trackedAt`) and in-place manual occurrence confirmation (`记录本期报名`) via `WalletRepository.changeOccurrence` keyed by `DealRadarCore.OccurrenceIdentity` (`stableID`, `kind`, `slotKey`) with stale-state protection and `ActionEventIdentity` pending IDs.
- **Synthetic receipt confirmation**: resolves shared-pool usage receipts (`−0.5 点` onto the two-card shared lounge pool) via real `SourceRepository.receipts` (`ReceiptConfirmationService`), and ambiguous enrollment receipts (`冬日加赠 · 餐饮挑战 / 出行挑战`) via atomic `SourceRepository.confirmPendingEnrollment` and scoped `undoPendingEnrollment` (no automatic card selection among multiple matches). The review panel allows period, holding and occurrence selection. Progress and award choices use `confirmPendingCampaignFact` without manufacturing an enrollment. Ignoring a campaign fact uses a versioned, workspace-scoped undo. Progress snapshots do not inflate the action badge.
- **Unified Wallet & targeted undo**: repeats shared pools under every linked card while counting once via `BalanceCalculator.deduplicatedTotalBalance`, keeps empty cards inline, groups unlinked entitlements under `独立权益`, and executes deductions, voucher usage, and targeted undo through `WalletRepository.recordEntitlementUse` and `softDeleteEntitlementLog` without clobbering peer actions.
- **Review boundaries**: a remaining balance is a checkpoint, not a deduction. The review panel refreshes eligible pools, can verify a signup cycle while binding a receipt, and lets the user select among existing vouchers with the same code. This is distinct from pairing codes to anonymous units after use: pairing happens in Wallet detail without a new receipt task or a redeemable QR image before confirmation.

## Non-Goals & Limitations

- Strictly synthetic, in-memory SQLite (`DatabaseContainer(inMemory: true)`) only; never touches the user's on-disk library, local AI inference, SMS/WeChat ingestion, Keychain, or network endpoints.
- Normal preview builds and contract tests remain unsigned. Only the native UI-test scheme uses the signed `Debug UI Tests` configuration.
- The XcodeGen project uses the local `DealRadarCore` and `DealRadarMacUI` products. `SyntheticWorkspaceStore` stays a thin UI adapter and read projection over real repositories and planners, never a second business-rules kernel.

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
```

## Preview app icon

The preview target compiles the editable [Icon Composer draft](Resources/PreviewAppIcon.icon) as its app icon. Open the document in Icon Composer to inspect its layers and appearance variants. The production target still uses its existing icon.

## Preview commands

Use the preview app’s **预览** menu in the macOS menu bar to simulate a new arrival or reset the in-memory sample data. The production app does not show this menu.

## Native interaction tests

The `DealRadarMacPreviewUITests` scheme drives the real preview window through XCUITest. It launches only the synthetic preview app, and each test starts with fresh in-memory data. The suite checks workspace shortcuts, click-to-type in the native search field, in-place global search and focus, the creation popover and AI sheet, the separate system Settings window and its routes back to the workspace, Pending receipt navigation, and pointer hover. It verifies that a Discovery row highlights on pointer entry and returns to its resting color on exit by sampling a small region of the row in memory. It also checks that the enrollment QR popover stays closed on hover, opens only on click, and contains only the code. Toolbar tests resize the native window near its minimum width and verify that Search, Pending, and New remain reachable, including when an airline page adds its member account action. They check that closing a popover preserves search and that accessibility exposes the button names, pending count, and sidebar selection. Compact detail tests verify that dates, cadence, and shared balances reflow without squeezing, that resizing preserves the selected offer, and that Tracking and Wallet actions remain reachable.

For local signing, install an Apple Development identity in Xcode and create `UITestSigning.local.xcconfig` in this directory with `DEVELOPMENT_TEAM = YOUR_TEAM_ID`. Use the team for that identity. The file is ignored by Git; do not commit signing identities or machine-local settings. The native UI-test scheme builds the synthetic app and runner with this local development signature. Normal Debug and Release settings and the production project are unchanged.

Run from the repository root in an unlocked, active macOS desktop session. Quit any manually opened copy of the preview first. Follow Xcode's normal authorization prompts if needed; do not change Gatekeeper or run the suite against the production app. Parallel execution is disabled to keep tests from competing for keyboard focus.

```bash
xcodegen generate --spec native-preview/project.yml --project native-preview

DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild test \
  -project native-preview/DealRadarPreview.xcodeproj \
  -scheme DealRadarMacPreviewUITests \
  -destination 'platform=macOS' \
  -parallel-testing-enabled NO \
  -derivedDataPath /tmp/dr-preview-ui-derived
```

Use `build-for-testing` instead of `test` to compile the preview and UI-test runner without exercising the desktop. On an unlocked Mac, the corresponding `test-without-building` command can run the compiled tests with the same derived data directory.

For visual accessibility checks beyond the automated suite, use the synthetic preview in light and dark appearances with Reduce Transparency and Increase Contrast. Check that the toolbar badge, search text, and popover actions stay legible near the minimum width. With Reduce Motion enabled, favorite an offer to show the undo notification and verify it appears without sliding. With VoiceOver enabled, confirm that it announces the current sidebar selection and the pending count, and that keyboard focus returns to the popover trigger when dismissed.
