# Swiss Knife Safe Preview v2.0 — isolated test app

This branch is a stand-alone test application, not the original Swiss Knife project.
Its entire checked-out tree is allowlisted. It uses standard SwiftUI, Foundation,
Darwin file operations within its own sandbox, and Apple's CryptoKit. There are no
third-party packages, embedded frameworks, entitlements, network requests, system
setting writes, legacy sources, or original build scripts. The history is not part
of the shallow CI checkout. Do not merge this isolated tree into the original branch.

## Порядок проверки / How to test

The app is intentionally English-language. Check the header says **v2.0** and
**Verified v2 synthetic sample opened.** Version 2 uses `SyntheticDraftV2` and
leaves the prior v1 synthetic folder untouched; checksum-free files are not migrated.

1. In **Local preview**, change Width/Height and switch Landscape preview. Only
   the drawing changes; the iPhone's settings and interface must remain unchanged.
2. Tap **Save sample and verify**: expect PASS [save]. Change the drawing without
   saving, tap **Reopen saved sample**: expect PASS [reopen] and the saved values.
   Close/reopen the app normally and verify the same saved dimensions. Results
   are in memory for the current app session; export before closing if needed.
3. In **Safe fault simulations**, tap each of the six buttons once. Each must
   display PASS independently; they use tiny separate synthetic cases, not real
   disk or memory exhaustion or device recovery.
4. In **New integrity checks • v2**, tap:
   - **Stale editor conflict**: PASS [stale-editor], the older save is refused
     and the newer 420 × 900 draft and journal are unchanged.
   - **Same-size PNG substitution**: PASS [same-size-png], another valid
     72-byte image is refused before decode; no save or overwrite.
   - **Legacy draft (no checksums)**: PASS [legacy-draft], the raw old JSON is
     refused and both files remain unchanged, no automatic migration.
5. Tap **Export synthetic JSON report** and save/share the v2 JSON file. It has
   separate case IDs, PASS/FAIL status and detail, plus entry counts. If testing
   stops or a result is FAIL, export immediately and do not retry failed operations.

Use no personal pictures or data, do not modify real settings, force system
recovery, fill storage, or exhaust memory. The app has no such functions.

The app-local transaction and draft reader implementations are copied from the
reviewed app-local safety commit `b4958a3cb8f282c6fe9ae15d014934e6c6490aa9` with only Apple-platform
imports. The startup journal remains the previously reviewed app-local implementation.
The isolated target omits all unrelated components. Unit tests call the same synthetic
harness methods as the visible buttons. The simulator-only smoke launch invokes all
nine fault-button methods and validates the app's local checksummed sample and report.

## Artifact and limitations

The workflow checks the exact tree before running tests and building one unsigned
iPhoneOS application. Its distinct bundle ID is `dev.yukinine.swissknife.safepreview`.
It verifies executable architecture, public linked system/runtime libraries,
exact IPA payload, version/build and Info.plist before uploading the IPA and SHA-256
checksum. The verified build artifact is uploaded independently of hosted simulator
boot availability. The subsequent simulator-only smoke launch must pass if a device
can boot; a genuine smoke-test failure is not an approved test release. If a hosted
simulator is unavailable or cannot boot, the workflow reports that UI launch is unverified.

The unsigned IPA is a testing artifact, not a signed deployment or App Store build.
Physical-device installation/signing, UI behavior on physical hardware, actual power
loss, iOS recovery and future device models have not been verified. This app tests
local-file behavior only and makes no claim about system-level safety.
