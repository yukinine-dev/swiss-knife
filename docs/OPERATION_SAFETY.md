# Protection coverage and remaining work

The iOS 15–27.3 claim is an aggregate of engine support. It is not evidence that a
particular write, backup, or restore works on every device/build. No new system-level
compatibility claims or privileged access mechanisms are introduced here.

## Implemented boundaries

| Operation | Preflight and backup | Recovery and limits |
| --- | --- | --- |
| Startup journal | Bounded regular JSON, schema check, atomic write, sync, readback | Isolated launch screen; explicit archival/reset. Does not recover the OS. |
| External package copy | Regular local file, 256 MiB cap, free-space reserve, shared operation lock, unique staging/destination | Source and previous copies are preserved. No automatic application. A killed copy can leave inert `.partial` data. |
| Icon theme archive extraction | Shared complete-directory validation, bounded streaming, CRC check | Publish a complete fresh workspace only. No partial success after extraction failure. This does not validate subsequent icon installation. |
| Passcode editor archive import | Same directory checks; image file selection; 64 MiB retained byte budget; CRC check | Any selected-file extraction error aborts import. Pixel decoding and system application need their own checks. |
| Wallpaper archive extraction | Same checks for editor/optimizer and callers of `TendiesExporter.extractSafely` | Does not certify wallpaper database writes, system resets, or backend behavior. |
| Wallpaper editor `project.json` | Named app-local file only; 2 MiB limit; original/replacement bytes and SHA-256; basic mode bits; free-space check | `prepared → writing → committed`, explicit `reverting → reverted`. Next launch blocks on unfinished operations. Restore verifies both snapshots and refuses a foreign edit. |
| Draft image assets | UUID names, bounded regular files, write/sync/readback before manifest save | Images referenced by retained snapshots survive cleanup. This is not an independent image-asset transaction journal. |
| Draft retention | At most 20 completed manifest records retained after a successful save | Any unfinished operation blocks pruning. All remaining image references are decoded before unused assets are removed. A failed cleanup is logged separately from save success. |
| Draft recovery export | Explicit user request; archive all app-local draft files including hidden journal; verify exported streams | Saved to Documents/RecoveryExports for copying off-device. Includes personal images. Export is not automatically sent anywhere. |
| Damaged/conflicting draft reset | Verify full export first, then move the old root to ArchivedDrafts | Starts an empty local draft; originals remain. No automatic deletion or system rollback. |
| Legacy backup deletion in Data Center | Refused because legacy records do not identify unused originals | Protects originals from that UI. Other legacy deletion paths are not certified by this guard. |
| Reviewed beta candidate | Manual selection of one PR; label plus independent write/maintain/admin approval of current SHA | Read-only build job; pinned commit; approval rechecked afterward. Produces a named artifact, not an automatic public release. |
| Stable release | Safety/policy tests before build; v* tag reachable from main | Main-branch protection/review rules must be configured by maintainers. A passing build is not device validation. |

## Archive limits

ZIPFoundation 0.9.20 is the existing app dependency. Shared extraction accepts ordinary
single-disk ZIP (no ZIP64), at most 256 MiB compressed, 128 MiB per file, 512 MiB expanded,
4096 entries, 32 path components, and 255 UTF-8 bytes per component. Extraction checks
actual bytes and CRC as they are consumed. It rejects absolute paths, `..`, `.`, empty
components, backslashes, colons, control characters, symlinks, case/Unicode aliases,
and file/directory conflicts. Existing nonempty or symlink destinations are rejected.
macOS metadata is skipped only after full path/budget validation.
A pre-existing target is never used as a merge destination for untrusted extraction.

These are app resource policies, not universal ZIP interoperability promises. The
limits intentionally reject some large or unusual packages accepted by older builds.
They do not validate nested archives or executable/CAML/package semantics, and do not
bound decoded image pixels merely by bounding encoded image bytes.

## Local transaction details

Production integration is currently **only the wallpaper editor draft manifest**.
The store has an explicit filename allowlist and is not connected to privileged file
writers. `.operations/<UUID>` contains `record.json`, `original.bin` when the target
existed, and `replacement.bin`. Writes are prepared and verified before recording intent
and changing the target. Restore verifies SHA-256 using CryptoKit (Swift Crypto in Linux
tests) and compares current bytes with the original/replacement. A conflict leaves the
file unchanged. An interrupted restore can be retried.

Checksums detect accidental corruption; the metadata is not authenticated against an
attacker already able to rewrite the application's private storage. Pre-write comparison
is not an atomic compare-and-swap against arbitrary external writers. The shared lock
serializes participating operations in this process only. Filesystem/hardware failure
can still prevent both writing and recovery. No system ownership, ACL, xattr, sandbox
access, or reboot-survival guarantees should be inferred from this app-local store.

Recovery storage is bounded at 64 MiB and 4096 directory entries; a single manifest is
limited to 2 MiB. Image storage is bounded at 512 MiB; archives are additionally limited
as above. Inert `.preparing-*` directories are created before any target change. Retired
terminal records may leave `.retired-*` directories if deletion fails; these still count
toward the quota. Neither kind is treated as an unresolved write to the target.

## System operation inventory: not yet covered by transactional recovery

| Surface / source | Changes needing separate validation | Required evidence before claiming safe rollback |
| --- | --- | --- |
| `Features/Resolution/ResolutionManager.swift` | Display override preferences and display-stack changes | Exact model/build and schema; original state; recovery that remains reachable with a broken display. |
| `Features/Fonts/` and font actions in `Core/Files/SwissKnifeManager.swift` | System font data | Matching original bytes/metadata and a demonstrated restore after loss of runtime access. |
| `Features/Passcode/Core/PasscodeModels.swift` and editor apply paths | Passcode assets via multiple backends | All affected files enumerated, per-build format validation, verified backups and completion/restore tests. |
| `Features/Wallpapers/Core/` and backend apply/reset paths | PosterBoard collections/databases and media | Consistent multi-file/database snapshot, backend-specific postconditions, tested rollback. Archive validation alone is insufficient. |
| `Features/IconThemes/IconThemeManager.swift` installation/fixup | Icon installation and later restoration | Verify every affected target and incomplete multi-file state; reopening the app is not independent recovery. |
| `Features/LockscreenFootnote/` | Lockscreen preference changes | Schema/version checks and conflict-aware restore with demonstrated access. |
| `Features/WalletCard/` | Artwork and bookkeeping | Existing per-feature backups are not certification; validate complete state and restore without assuming availability. |
| `Features/FileManager/SantanderView.swift` | Arbitrary user-selected filesystem operations | Path-specific permissions, recoverability, and confirmation. A generic app-local transaction cannot certify arbitrary targets. |
| `Core/Files/SwissKnifeManager.swift` shared writers and process controls | Privileged writes, ownership changes, respring/process actions | Explicit target/operation contracts and independent safety review. Not altered by this change. |
| Native/FFI engines and legacy archive paths | Behavior below Swift call sites | Separate review; not covered by the shared archive or app-local transaction tests. |

These legacy system operations have **not** been globally disabled or retrofitted with
rollback by this change. They remain unverified for this protection layer. There is no
new capability resolver claiming that backup presence makes them recoverable.

`operation-inventory.json` lists candidate Swift write/copy/delete sites, generated with
`python3 scripts/audit_file_operations.py`. Its exclusions are explicit. It is a review
starting point, not proof that every direct/native/indirect write has been found.

## Device acceptance checklist

- Build with Xcode; verify the ordinary UI and recovery UI in Russian/English.
- Save a draft, edit it, close the app, and restore the preceding version from recovery.
  Verify the retained images as well as `project.json`.
- Interrupt each journal phase; retry restore; confirm no pending record is rotated away.
- Alter the current manifest after saving; restore must report a conflict, not overwrite.
- Damage a backup; restore must fail. Export and archive/reset must preserve the old data.
- Fill storage; saves must display an error and retain the prior valid manifest.
- Import malformed/path-conflicting/oversized packages in each integrated importer.
  No partial extraction may be reported as a successful package.
- Verify legacy backup deletion is blocked in Data Center.
- Try beta admission with a draft, unreviewed head, stale approval and changes-requested
  review. All must fail. After a successful reviewed build, verify the artifact SHA.

Unit tests exercise local safety behavior and failure injection, not SpringBoard,
kernel behavior, exploit reliability, or survival of an iOS boot loop.

## Validation in this change

- 45 Swift XCTest cases passed on Linux with Swift 6.2, including interrupted writes
  and restores, damaged backups, archive traversal/collisions/CRC errors, resource
  budgets, recovery export, and retention of unfinished records.
- 9 Python review-policy tests passed.
- Production safety sources passed type checking with Swift 5 language mode and
  default MainActor isolation. Changed SwiftUI files passed parser checks.
- Recovery localization keys, workflow YAML, and diff whitespace were validated.
- The iOS SDK build and device checklist have not been completed in this Linux
  environment. The previous GitHub build was cancelled; that is not a successful build.

### Display backup hardening

Earlier Custom Display backup handling required a readable dictionary plist before applying changes. In the current read-only revision, no display change is permitted.
Missing, malformed, empty, or symlink backup files cannot authorize a restore;
legacy empty absence markers are deliberately rejected. No missing-backup path
removes the live plist. Newly captured backups are synchronized and read back,
existing backups are validated without replacement, and failed atomic writes
are not retried as truncating writes. Manifest dates use matching ISO 8601 codecs.

This is conservative: a device with no original override plist cannot apply a
new override through this path. These checks do not certify display compatibility,
provide cross-process locking, authenticate legacy backups, or guarantee recovery
when iOS cannot launch the app. The historical system-service restart behavior is no longer available from the display feature.

### Display admission

Custom Display is read-only. New overrides, unverified system-backup restoration,
system-setting access and display-service restarts are disabled in this feature.
This applies regardless of engine or configuration; there is no settings override.
The local backup may be inspected and exported only as unverified diagnostic data.
A readable plist does not prove safe restoration. This does not retrofit other
system features or make arbitrary file-manager operations safe.
See [recovery handoff](RECOVERY_HANDOFF_RU.md) for the remaining work and acceptance criteria.

### System recovery protocol foundation (not integrated)

The separate system metadata journal and exact-configuration evidence model are now
implemented and tested. File storage serializes participating processes and retains
an uncertainty marker after interrupted writes. The shipped evidence catalog is empty.
These modules are not connected to system writers, startup recovery or backup cleanup.
No independent service or system restore implementation is supplied, and display
admission stays closed. See [protocol and remaining blockers](SYSTEM_RECOVERY_PROTOCOL.md).

### Package copy and archive path hardening

External copies open the selected file without following its final symlink and inspect
the opened descriptor; a substituted FIFO cannot block the importer. Staging uses
exclusive private creation. Before publishing, the importer synchronizes the staged
file, rereads its bytes with a bounded SHA-256 comparison, and refuses a changed source
identity, size or modification/change timestamp. A failed verification discards only
its temporary copy; earlier imports and the source are not modified by the importer.

Archive validation also rejects inconsistent case or Unicode spelling of directory
prefixes, including implicit parent directories and later explicit directory entries.
This prevents the same package from creating different directory layouts across
case-sensitive and case-insensitive filesystems. It still permits consistently spelled
shared directories and rejects the whole archive before extraction on ambiguity.

The copy checks are for ordinary app-local import and accidental corruption, not an
authenticated snapshot of hostile external storage. They do not prove package origin,
validate the meaning of its contents, or certify any subsequent system-level tweak.
The new regression cases cover changed sources, staging corruption, interrupted copies,
and ambiguous ancestor paths. Swift/Xcode execution was not available in the editing
environment; these additions require an actual test run before release.

### Recovery archive and journal hardening

Recovery exports enumerate all regular files (including hidden journals), count
both files and directories against the archive entry budget, and fail if enumeration
fails or a directory spelling is ambiguous. Every source file is hashed with SHA-256
before compression; every archived file must match the expected path, length and
hash. A second enumeration and hash pass rejects ordinary source edits, removals,
or additions before publication. Empty directories are not archived. Existing destinations, including dangling symbolic links, are refused. The cooperating
operation lock remains held through the verified export and subsequent archive/reset
callback, so a participating draft writer cannot intervene in that gap. These checks
are not an atomic snapshot against arbitrary external writers or a guarantee against
physical power loss.

New local draft operation records use schema 2 with explicit prior-file presence
evidence. A damaged or missing original hash cannot authorize deleting an existing
draft. A legacy schema 1 record with a verified original can still be restored;
a legacy absence record cannot authorize deletion because it lacks explicit evidence
of prior absence. If retained backups are damaged or uncertain, new writes and
pruning are refused rather than erasing potentially important recovery evidence.
The old draft can be archived and reset explicitly without deleting it. Writes
also recheck the original after persisting intent, reducing the window for losing
a concurrent edit. The record metadata is not authenticated against hostile writers.

The new app-local regression tests cover source additions and modifications during
export, ambiguous recovery directories, destination symlinks, lock coverage, edits during persisted intent,
missing original evidence, prior damaged snapshots and legacy compatibility.
The previous Linux run 51375951289 passed 83 Swift and 9 policy tests on 2066ec1.
Results of these additional tests must be confirmed on the new commit.

### Read-only display safety boundary

The feature's system writer, restore path, cache updates and restart implementation
have been removed from the shipped Display manager. Compatibility entry points
fail closed or log a refusal; the view has no apply/reset controls and is available
without an engine. The on-device dimensions are labelled as currently reported,
not proof of the original/native setting. Local backup inspection is size-bounded
and refuses symlinks, special files, malformed or oversized dictionaries. Export
preserves the unverified local bytes for the user without authorizing restoration.

No supported independent display recovery has been validated. A known preset,
numerical range, verified local copy, or in-app timeout cannot establish protection
from an unresponsive display or boot failure. Official Apple recovery guidance is
provided separately and does not guarantee reversal of a system tweak.

macOS runner validation exposed a path alias issue when enumerating recovery folders under `/var`. Recovery export now derives relative paths using consistently resolved path components and rejects entries outside the verified root or special files. Actual macOS rerun evidence is still required.

### App-local display preview

Display now provides a schematic comparison of currently reported dimensions and
an independently editable candidate. The candidate is ephemeral view state;
selecting a preset or resetting the drawing changes no device/system setting and
does not authorize restoration. Bounded geometry computes a vector drawing within
the actual view, never an image buffer at the chosen dimensions. Invalid numeric
input yields no candidate. The illustration is deliberately not a reconstruction
of the iOS home screen and its input limits are not compatibility limits. The
read-only admission policy, local-backup export and system-operation block remain
unchanged. Swift unit tests cover bounded geometry and invalid inputs; source
policy tests guard against accidentally connecting the preview to a system writer.
