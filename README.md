# Swiss Knife Safe Preview — isolated test app

This branch is a stand-alone test application, not the original Swiss Knife project.
Its entire checked-out tree is allowlisted. It uses standard SwiftUI, Foundation,
Darwin file operations within its own sandbox, and Apple's CryptoKit. There are no
third-party packages, embedded frameworks, entitlements, network requests, system
setting writes, legacy sources, or original build scripts. The history is not part
of the shallow CI checkout. Do not merge this isolated tree into the original branch.

## What to check

- Change the dimensions of the **drawing only**, then save the synthetic project,
  close/reopen the safe app, and reopen the saved sample.
- Run the separate synthetic fault buttons: artificial disk-space refusal, interrupted
  save plus local recovery, damaged/missing fixture, readback failure, and interrupted
  startup journal.
- Verify PASS/FAIL results and export the synthetic JSON report through the standard
  document exporter. This is not a real image editor, ZIP importer, or device recovery tool.

The local transaction, startup journal and draft reader implementations are copied
from the reviewed app-local safety commit `7421bb65039a4cb7275bfe378f28c622ae37f726`
with only Apple-platform import/conditional adjustments. The safe target omits all
components associated with other functionality. Its tests exercise the same synthetic
harness methods called by the buttons and the corresponding isolated core tests.

## Artifact and limitations

The workflow for this branch checks the exact tree before running tests and building
one unsigned iPhoneOS application. Its distinct bundle ID is
`dev.yukinine.swissknife.safepreview`. It verifies the executable architecture, linked
system/runtime libraries, exact IPA payload, and Info.plist before uploading the IPA
and SHA-256 checksum. It also attempts an ordinary isolated simulator launch if an
iPhone simulator is available.

The unsigned IPA is a testing artifact, not a signed deployment or App Store build.
Physical-device installation, signing, user interface behavior on physical hardware,
real power loss, iOS recovery and future device models have not been verified. This
app tests local-file behavior only and makes no claim about system-level safety.
