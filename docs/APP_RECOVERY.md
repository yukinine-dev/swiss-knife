# App recovery and safety boundary

This change provides **app startup recovery, non-destructive external package import,
validated archive extraction, and local wallpaper-draft recovery**. See
[the operation coverage matrix](OPERATION_SAFETY.md) for precise integration boundaries.
It does not provide universal tweak rollback, kernel recovery, SpringBoard safe mode,
or protection against an iOS boot loop. A successful build or an app heartbeat is not
proof that a system modification is safe.

## Startup behavior

Every cold launch starts at a small SwiftUI screen. The user must choose **Open Swiss
Knife** before the normal interface, shared manager, logging bridges, keep-alive,
localization swizzling, or explicit kernel initialization are created/invoked by the
app entry point. This extra tap is intentional: a cold-launch URL is not guaranteed
to arrive before SwiftUI constructs the ordinary content view. Recovery itself uses
a separate Russian/English string catalog; other languages fall back to English.
Linked framework load-time initializers and OS/framework failures before SwiftUI
remain outside this gate's control.

Before allowing normal startup, the app atomically writes, synchronizes, and reads
back `Library/Application Support/Safety/startup.json` within its own sandbox.
It records `starting`, then `foreground` after the normal startup task has completed
and the scene has remained active for ten seconds. This is only an app startup marker.
On background transition a validated session records `background`. A session that
never completed startup stays `starting`. Foreground resumption records `foreground`.

On the next process launch, `starting`, `foreground`, or an explicit recovery request
shows the recovery explanation and requires confirmation to retry normal startup.
An unfinished session is **not labelled a confirmed crash**: force quitting,
interruption, and OS termination can produce the same evidence. There is no crash
handler or reliance on `applicationWillTerminate`.

Multiple windows are disabled: one scene going into the background must not mark
another scene's active session as finished. Already-issued operations are not
cancelled by a journal error or a request for recovery.

## Journal failures and diagnostics

Unreadable, malformed, oversized, or unknown-schema journals block normal startup.
Read errors are not treated as an empty journal. A write/readback failure in a running
session disables the ordinary UI and covers it with diagnostics; it does not claim
to unload existing subsystems or cancel operations already running.

The recovery screen can export JSON with app/OS version, previous/current startup
records, and the journal error. It does not collect package contents, full application
logs, pairing records, or device identifiers. Error descriptions may contain app-local
paths. Export does not require the normal manager or logger.

The user may explicitly archive a damaged journal and create a fresh recovery-marked
journal. The original bytes are copied first; no archive is automatically rotated or
deleted. Non-regular files and originals larger than 1 MiB are not reset in-app.
This action does not change settings, delete backups, or undo tweaks. It is unavailable
while a normal session is running. Journal writes/readback cannot promise survival
of all hardware/storage failures or restore access to a device that cannot boot.

`swissknife://recovery` (optionally with one trailing slash) only requests this recovery
screen. It accepts no commands, tokens, file paths, query parameters, or fragments.
In a running normal session it persists a request for the next launch and tells the
user to close/reopen the app; it does not pretend that the current process has become
an isolated safe process. A link cannot rescue an OS that cannot open the app.

## External package import

Opening a package while on the startup/recovery screen does not start normal subsystems.
The user is told to open the normal interface and reopen the file. Normal-mode imports
require confirmation and copy into a unique filename in the app's Documents folder:

- Only local, nonempty regular `.passthm` / `.tendies` files, up to 256 MiB.
- Directories and symlinks are rejected; reads are bounded and performed off the UI actor.
- A hidden `.partial` staging file is renamed only after the copy completes and is flushed.
- Prior packages and the source are never removed or overwritten, including when the
  source is already in Documents.
- Failed copies do not emit success notifications. A process kill can leave a hidden
  partial file; it is not presented as an importable package or automatically applied.
- External opens no longer dispatch the existing feature notifications: some of those
  handlers immediately apply packages. The saved copy must be selected manually from
  the relevant feature. Internal feature import/apply flows are otherwise unchanged.

The initial external copy does not unpack the archive. Integrated icon-theme,
passcode-editor and wallpaper extractors now use shared path, size, count and CRC
checks described in OPERATION_SAFETY.md. System compatibility and native/FFI import
paths remain outside that guarantee.

## Verification

`swift test` (Swift 6.2+) exercises the production Foundation-only safety files, with no
exploit engines or device calls. The Build IPA workflow runs this suite before building.
Tests cover restart persistence, interrupted initialization, recovery requests,
background/foreground transitions, corrupt/future/oversized journals, write/readback
failures, explicit archival, symlinks, repeated imports, same-directory source imports,
oversized packages and destination failures.

Validation of the initial startup layer in the Linux workspace: 23 XCTest cases passed
with the official Swift 6.2 toolchain; the safety core also passed type checking with
Swift 5 language mode and default MainActor isolation (matching the app settings).
The changed UI files passed Swift parser checks; the recovery catalog and Info.plist
passed JSON/plist validation. **No iOS SDK build or iPhone test has been performed locally.**

Required macOS/iPhone checks before shipping:

1. Build the IPA with Xcode and confirm Recovery.xcstrings is included with Russian and
   English fallback. Check both system language and the app's selected language.
2. Cold-launch normally and via `swissknife://recovery`; confirm no normal manager,
   keep-alive, bridges or explicit kernel initialization runs before **Open Swiss Knife**.
3. Terminate during startup and after ten seconds active. Relaunch: recovery explanation
   appears, without claiming a proven crash or a system rollback. Also test normal
   background/foreground transitions and iPad single-window behavior.
4. Corrupt the app-local journal and inject a storage failure. Confirm blocked normal
   UI, working diagnostic export, and preservation of old bytes during explicit reset.
5. Request recovery from the main screen while running; verify the request survives lifecycle
   changes and is honored on the next launch.
6. Import the same local package twice, including from the app's own Documents. Verify
   two independent copies and the unchanged original. Cancel imports, test a missing
   source and a full disk. No import may automatically apply a package.
7. Test a valid external file open while at the launch gate. It must explain the deferred
   import rather than start normal mode implicitly.

Do not test boot-loop scenarios on a primary device. App-local snapshots cannot replace
an external device backup. Follow Apple's model-specific recovery instructions if the
phone cannot boot. Recovery/DFU does not expose arbitrary files for a plist rollback;
Restore erases the device and may require a currently signed iOS version.

## Still outside this change

System tweak backups/rollback, per-feature preflight validation, restoration after loss
of privileged access, and independent recovery when iOS cannot launch the app all need
separate evidence and design. No compatibility or exploit coverage claims are expanded
by this work. The advertised iOS range is an aggregate of engines, not a guarantee that
every feature or recovery path works on every build in the range.
