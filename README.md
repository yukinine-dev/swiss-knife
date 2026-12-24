# Swiss Knife Safe Preview v3.0 — isolated test app

This branch is a stand-alone test application, not the original Swiss Knife project.
Its entire checked-out tree is allowlisted. It uses standard SwiftUI, Foundation,
Darwin file operations within its own sandbox, and Apple's CryptoKit. There are no
third-party packages, embedded frameworks, entitlements, network requests, system
setting writes, legacy sources, or original build scripts. The history is not part
of the shallow CI checkout. Do not merge this isolated tree into the original branch.

## Порядок проверки / How to test

Check the header says **Isolated, offline test app • v3.0** and the startup message
says **Verified v3 synthetic sample opened.** Version 3 keeps the verified v2
synthetic file format and folder; the old v1 sample is not migrated.

### New visual comparison

In **Resolution comparison • v3**, the 1170 × 2532 reference is a fixed synthetic
example, not the iPhone's reported dimensions. No phone interface or settings are
changed and all results refer to the rectangles of a generic interface.

1. Choose **Example sizes → Match reference · 1170 × 2532**. The report should show
   13 fully visible, 0 partial, 0 outside. Tap **Open full-screen comparison**,
   switch **Demo reference / Candidate**, and tap **Done** to return.
2. Choose **Half-size · 585 × 1266**. It should show 0 fully visible, 5 partial,
   8 outside; the five clipped fragments are orange rather than shrunken to fit.
   Open the full-screen comparison, switch drawings and tap Done.
   Tap **Check selected drawing** to record PASS [preview-selected] and these
   values in the JSON report. PASS means bounded drawing math, not a safe iOS size.
3. Try **Landscape · 2532 × 1170**, **Extreme narrow · 1 × 8192**,
   **Extreme short · 8192 × 1** and **Large square · 8192 × 8192**. The drawing
   stays inside the canvas and the text report remains readable; clipped or
   outside blocks are expected. Check selected drawing can record each case.
4. In **Preview geometry checks • v3**, tap **Check reference fit**,
   **Check cropped example**, **Check extreme preview sizes**. Expected PASS
   [preview-reference], PASS [preview-clipping], PASS [preview-extremes].

The drawing uses bounded visible intersections rather than an image sized to the
candidate. All font/icon examples are synthetic; their rectangles are checked,
not OS glyph metrics or responsive UI behavior. Geometry cannot predict whether
a real display change causes a black screen. System application is unavailable.

### Previous file checks

The sliders in **Local saved sample (v2 file checks)** belong to a separate
synthetic file: **Save sample and verify** → PASS [save], change the sliders
without saving and **Reopen saved sample** → PASS [reopen] and the saved values.
The six **Safe fault simulations** and three **Image integrity checks (v2)**
remain unchanged and can still be tested. The geometry comparison does not
write the local saved sample.

### Report

Tap **Export synthetic JSON report** and save/share the v3 JSON file. It has
separate case IDs, PASS/FAIL status and detail, plus entry counts. If a result is
FAIL or the app becomes unresponsive, stop testing, export if possible and do not
retry failed operations. Report entries are in memory for the current app session;
export before closing if needed. No personal pictures or data are required;
do not change real settings, force system recovery, fill storage, or exhaust memory.

## Source and build isolation

The app-local transaction and draft reader implementations are from reviewed
app-local safety commit `b4958a3cb8f282c6fe9ae15d014934e6c6490aa9`, with only
Apple-platform imports. The geometry is copied byte-for-byte from reviewed
app-local preview commit `f329714ba9df0eef32faf7e186f24a7927a92c88`. The isolated vector sample copies
the same bounded drawing code. The startup journal remains the previously reviewed
app-local implementation. The release target omits all unrelated components.

The workflow checks the exact tree before running tests and building one unsigned
iPhoneOS application. Its distinct bundle ID is `dev.yukinine.swissknife.safepreview`.
It verifies executable architecture, public linked system/runtime libraries,
exact IPA payload, version/build and Info.plist before uploading the IPA and SHA-256
checksum. If a simulator can boot, an explicit simulator-only launch must pass the
thirteen synthetic methods and present the full-screen comparison modal. A genuine
smoke-test failure is not an approved test release; if boot infrastructure fails,
the workflow reports that UI launch is unverified.

The unsigned IPA is a testing artifact, not a signed deployment or App Store build.
Physical-device installation/signing, UI behavior on physical hardware, actual power
loss, iOS recovery and future device models have not been verified. This app tests
local-file behavior and synthetic geometry only, not system-level safety.
