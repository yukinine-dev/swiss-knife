# System recovery protocol foundation

Status: **not integrated with system writers; display admission remains closed**.
No device/build is approved. No independent service, service installer, authenticated
IPC transport, privileged restore writer, or early-boot integration is implemented here.
This document describes the new metadata foundation and the remaining integration contract.

## Exact evidence matrix

`SystemRecoveryMatrix.reviewed` is an empty, source-reviewed catalog. Each future row
identifies one feature, hardware model, exact OS build, application method, recovery
method, HTTPS test report and test date. Every fault scenario in the Russian handoff
must have passed, including unavailable recovery service, reboot and concurrent edits.
Duplicate matching rows fail closed. Engine support ranges never match a specific row.
Passing synthetic unit tests does not populate this catalog. A complete row is only
a prerequisite: it does not attest the currently running recovery service or open
`DisplayChangeAdmission`, which unconditionally rejects resolution changes, legacy system restore, display restart, and system override inspection. The display feature now has no system mutation implementation; only local diagnostic export is available.

## Separate system-operation journal

`SystemOperationJournal` is a metadata state machine. It has no target-file writer
and does not reuse the wallpaper draft transaction store. Each record retains an
operation UUID, exact configuration, backup UUID, original/replacement SHA-256 values,
recovery-service session UUID, timestamps, phase and any restore error. Digest syntax
is validated; this layer does **not** capture or hash a backup, prove it is correct,
or restore file metadata. Those responsibilities belong to the future service.

The legal phase edges are:

```text
prepared -> applying -> awaitingConfirmation -> committed
    |           |                 |
    +-----------+-----------------+----> reverting -> reverted
                                           |
                                           +-> recoveryFailed -> reverting
```

The future coordinator must persist and read back `applying` before touching a
system target; it may record `awaitingConfirmation` only after independently verifying
the replacement. The 30-second confirmation deadline starts at preparation and is
never extended. Confirmations at the deadline, confirmations for another operation or
service session, and clock rollback are rejected. The session UUID binds protocol
messages; it is **not an authentication credential**. No public recovery URL invokes
confirmation. A future IPC layer must authenticate its peer and recheck live service
readiness and current target state before invoking protocol transitions.
The persisted wall-clock deadline is not a trusted elapsed-time measurement across
suspension, clock changes or reboot. The future service needs an independent monotonic
timer within its live session; after restart or uncertain elapsed time it must reconcile
pending work and restore rather than accept a delayed confirmation.

Every nonterminal phase, including `prepared` and `recoveryFailed`, blocks new work
and is returned by `pendingRecovery()` after reopen. The service must independently
inspect the target and verified backup before choosing how to proceed. No timestamp
automatically declares a record successful. `reverted` may be recorded only after the
service has verified the original state. Foreign target edits must cause an explicit
recovery failure without overwriting them. This metadata module cannot enforce that
comparison against a system writer because it performs no target I/O.

There is deliberately no prune, backup-delete or reset API. All backup IDs remain
referenced, including terminal operations. At 128 retained records or 1 MiB of JSON,
new preparation stops; a reviewed export/retirement protocol is needed before release.
The existing draft export does not export this separate journal or its future backups.

## File storage and trust boundary

`SystemJournalFileStorage.provision` creates a **new** mode-0700 directory under a
caller-provisioned trusted parent. An existing root, even one missing its journal,
cannot be reinitialized. `openExisting` requires a valid existing journal. Provisioning
failure preserves the directory rather than attempting an automatic reset.

A stable mode-0600 `journal.lock` and `flock` serialize the complete read/modify/write
sequence across participating processes; a per-instance lock rejects reentrant calls.
Descriptors are opened relative to the directory descriptor. Symlink roots, lock files,
and journals are rejected; journal and lock hardlinks are rejected. The trusted parent
and root must remain under the service's control: a process able to replace the lock
file or rewrite metadata can defeat this cooperative protocol. No hostile-storage
authentication, atomic comparison with arbitrary system writers or sandbox access is
provided.

Before a journal write, storage checks available space with a 64 MiB reserve, persists
`journal.uncertain`, writes an exclusive fresh temporary file, synchronizes it, renames
it over the journal, synchronizes the directory and reads back the result. Only then
is the uncertainty marker removed and the directory synchronized again. There is no
truncating fallback. An interrupted or failed write that leaves the marker blocks
all participants after restart, retaining the current journal and any temporary file.
A diagnostic tool must examine that state; this patch supplies no automatic repair.
Marker creation can itself fail before any journal change. Final marker-removal sync
can fail after the journal is already synchronized; the caller must still treat the
operation as failed. `fsync` and readback are not a physical-device power-loss guarantee.

Records are bounded and strictly decoded. Missing, malformed, oversized, duplicate,
unsupported-schema and logically inconsistent records are errors, never empty state.
Only one nonterminal record is allowed. Storage cannot recover an unavailable iOS
filesystem, launch a daemon after reboot or make system changes boot-loop safe.

## Remaining release blockers

1. Implement a supported independently installed service and authenticated transport;
   do not install it through a new protection bypass or infer readiness from an exploit.
2. Verify complete original bytes and metadata, free space for backups and rollback,
   current state, durable service readiness, and exact evidence before preparing work.
3. Implement conflict-aware target writes and restore with a shared service lock.
4. Integrate the operation-specific confirmation UI and independent timeout handling.
   Keep confirmation unreachable from public URLs.
5. Integrate startup/reboot reconciliation, visible error reporting and verified export
   outside the device. Protect referenced backups across all participating cleanup paths.
6. Build with the full iOS SDK and run the complete physical-device fault matrix on each
   exact supported configuration. Record evidence before any admission change.

Unit tests cover protocol metadata, persistence boundaries and cooperative locking.
They do not certify system-file rollback, service availability, respring or reboot.

## Validation of this foundation

- 78 Swift XCTest cases passed on Linux with Swift 6.2 (28 added in this continuation).
  New cases exercise exact evidence matching, all pending phases, stale confirmation,
  invalid records, retention limits, low space, lost locks, symlink rejection and
  injected interruption at each durable-write boundary.
- 9 existing Python review-policy tests passed.
- The new production sources typecheck in Swift 5 mode with default MainActor isolation.
- Full iOS SDK compilation and physical-device validation remain outstanding.
