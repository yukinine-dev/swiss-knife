# Swiss Knife Safe Preview v4.0 — isolated test app

This branch is a stand-alone test application, not the original Swiss Knife project.
Its entire checked-out tree is allowlisted. It uses standard SwiftUI, Foundation,
Darwin file operations within its own sandbox, and Apple's CryptoKit. There are no
third-party packages, embedded frameworks, entitlements, network requests, system
setting writes, legacy sources, or original build scripts. The history is not part
of the shallow CI checkout. Do not merge this isolated tree into the original branch.

## Порядок проверки / How to test

Check the header says **Isolated, offline test app • v4.0** and the startup message
says **Verified v4 synthetic sample opened.** Version 4 keeps the verified v2
synthetic file format and folder; the old v1 sample is not migrated.

### New iPhone mock

In **iPhone home-screen mock • v4**, choose **Mock model**. The frame is a stylized
phone body based on Apple's published body proportions and native rectangular
panel dimensions, not detection of the iPhone running the app:

- [iPhone 16 Pro Max (Apple)](https://support.apple.com/en-us/121032) — 1320 × 2868.
- [iPhone 16 Pro (Apple)](https://support.apple.com/en-us/121031) — 1206 × 2622.
- [iPhone 15 Pro Max (Apple)](https://support.apple.com/en-us/111828) — 1290 × 2796.
- [iPhone 16 (Apple)](https://support.apple.com/en-us/121029) — 1179 × 2556.

These are not an allowlist of valid iOS resolutions. The body, pill/cutout, colors,
wallpaper, icons, status and dock are vector illustrations; no actual iOS screen
or personal data is used. The centered candidate viewport is fitted without
stretching inside the fixed model mask. The home-screen sample rectangles stay
fixed, so changing numbers makes their scale and clipping visible. Orange
outlines mark visible clipped fragments instead of covering their content.
At extreme sizes only bounded visible fragments are drawn, never a bitmap or
huge font sized to the candidate. The fit report checks 28 rectangular sample
regions, not real system layout, cutout/safe-area geometry, or glyph metrics.

1. Choose **iPhone 16 Pro Max**, then **Example sizes → Model size · 1320 × 2868**.
   The mock shows 28 fully visible, 0 partial, 0 outside, with status, labeled
   icons and dock. Tap **Open full-screen iPhone mock**; choose **Before
   (reference)** and **After (mock)**. They are identical at model size.
2. In the full-screen mock, choose **Half-size · 660 × 1434**. The body remains
   the same while sample icons enlarge around the center: 6 fully visible,
   10 partial, 12 outside. Visible clipped content has orange outlines.
   Toggle Before/After again, and tap **Check selected mock** to record
   PASS [home-selected] with this model, size and counts. Tap **Done**.
3. Switch **Mock model** to **iPhone 16 Pro**, or another listed model.
   Its published dimensions change immediately. Try Landscape and extreme
   example sizes or type custom whole numbers 1…8192; no real display setting
   changes. A PASS only checks bounded mock geometry.
4. In **Home mock checks • v4**, tap **Check reference fit** → PASS [home-reference],
   **Check centered crop** → PASS [home-crop], **Check phone models** → PASS
   [home-models], **Check extreme mock sizes** → PASS [home-extremes].

### Previous local data checks

The sliders in **Local saved sample (v2 file checks)** belong to a separate
synthetic file: **Save sample and verify** → PASS [save], change without saving
and **Reopen saved sample** → PASS [reopen]. Old v2 fault/integrity checks
and test cases remain available. The home mock does not write that sample.

Tap **Export synthetic JSON report** and save/share the v4 JSON. Each entry
contains a case ID, PASS/FAIL and detail; entries may repeat. If a result is
FAIL or the app becomes unresponsive, stop testing, export if possible and
do not retry failed operations. Report entries are in memory for the current
app session; export before closing if needed. No personal pictures or data are
required. Do not change real settings, force system recovery, fill storage,
or exhaust memory.

## Source and build isolation

The app-local transaction and draft reader implementations are from reviewed
app-local safety commit `b4958a3cb8f282c6fe9ae15d014934e6c6490aa9`, with only
Apple-platform imports. The geometry is copied byte-for-byte from reviewed
app-local preview commit `6e47f3763630a8c5bedd1d300c9c40e20e8ac23c`. The isolated vector phone Canvas
copies the exact same drawing code. The startup journal remains the previously
reviewed app-local implementation. The release target omits all unrelated components.

The workflow checks the exact tree before running tests and building one unsigned
iPhoneOS application. Its distinct bundle ID is `dev.yukinine.swissknife.safepreview`.
It verifies executable architecture, public linked libraries, exact IPA payload,
version/build and Info.plist before uploading the IPA and SHA-256 checksum.
When an iPhone simulator can boot, three explicit simulator-only launches
verify fourteen synthetic methods, actually present the full-screen mock in
before/after/alternate-model state, check the laid-out body/screen/viewport
and capture actual screenshots. These snapshots are a separate CI artifact,
not included in the IPA. If boot infrastructure fails, the workflow reports
that visual launch is unverified. A genuine smoke-test failure is not an
approved test release.

The unsigned IPA is a testing artifact, not a signed deployment or App Store build.
Physical-device installation/signing, UI behavior on physical hardware, actual power
loss, iOS recovery and future device models have not been verified. This is a
visual app-local approximation, not an actual system preview or prediction of
black screens. System application is unavailable.
