#!/usr/bin/env python3
"""Verify the standalone test tree and unsigned app payload; no device access."""
import argparse
import pathlib
import plistlib
import re
import stat
import subprocess
import zipfile

ROOT = pathlib.Path(__file__).resolve().parents[1]
SOURCES = {
    "Sources/Core/OperationGate.swift",
    "Sources/Core/DisplayPreviewDimensions.swift",
    "Sources/Core/LocalFileTransactions.swift",
    "Sources/Core/LocalDraftReader.swift",
    "Sources/Core/LaunchSafetyStore.swift",
    "Sources/Core/SyntheticHarness.swift",
    "Sources/App/SafePreviewApp.swift",
}
EXPECTED = SOURCES | {
    ".github/workflows/safe-preview.yml", "Package.swift", "README.md",
    "SafePreview.xcodeproj/project.pbxproj", "Tests/SyntheticHarnessTests.swift",
    "Tests/LaunchSafetyStoreTests.swift", "Tests/LocalDraftReaderTests.swift",
    "Tests/LocalFileTransactionsTests.swift", "Tests/DisplayPreviewDimensionsTests.swift",
    "scripts/verify_isolation.py",
}
IMPORTS = {"Foundation", "Darwin", "CryptoKit", "SwiftUI", "UniformTypeIdentifiers",
           "XCTest", "SafePreviewCore", "PackageDescription"}

def require(condition, message):
    if not condition:
        raise SystemExit(message)

def verify_tree():
    rows = subprocess.check_output(["git", "ls-files", "-s", "-z"], cwd=ROOT).split(b"\0")
    paths = set()
    for row in rows:
        if not row:
            continue
        metadata, raw_path = row.split(b"\t", 1)
        mode, digest, stage = metadata.decode().split()
        path = raw_path.decode()
        require(mode == "100644" and stage == "0", "Unexpected mode: " + path)
        paths.add(path)
    require(paths == EXPECTED, f"Unexpected tree: extra={paths-EXPECTED}, missing={EXPECTED-paths}")
    for path in SOURCES | {p for p in EXPECTED if p.startswith("Tests/")} | {"Package.swift"}:
        text = (ROOT / path).read_text()
        imports = set(re.findall(r"^\s*(?:@testable\s+)?import\s+(\w+)", text, re.M))
        require(imports <= IMPORTS, f"Unexpected imports in {path}: {imports-IMPORTS}")
        for forbidden in ("@_silgen_name", "dlopen(", "dlsym(", "mach_vm_", "task_for_pid(",
                          "Process(", "/System/", "/var/mobile/", "NSAppleScript",
                          "URLSession", "UIApplication.shared", "PHPhotoLibrary",
                          "NSHomeDirectory()", "posix_spawn(", "execve(", "UIScreen", "UIDevice",
                          "CFPreferences", "DisplayChangeAdmission", "ResolutionManager", "SwissKnifeManager"):
            require(forbidden not in text, f"Disallowed source reference in {path}")
    project = (ROOT / "SafePreview.xcodeproj/project.pbxproj").read_text()
    require(project.count("isa = PBXNativeTarget;") == 1, "Expected exactly one app target")
    require(set(re.findall(r'path = "(Sources/[^"]+)"', project)) == SOURCES, "Project sources mismatch")
    for forbidden in ("PBXShellScriptBuildPhase", "XCRemoteSwiftPackageReference", "CODE_SIGN_ENTITLEMENTS",
                      "OTHER_LDFLAGS", "FRAMEWORK_SEARCH_PATHS", "LIBRARY_SEARCH_PATHS"):
        require(forbidden not in project, "Disallowed project element: " + forbidden)
    require(".package(" not in (ROOT / "Package.swift").read_text(), "Unexpected package dependency")
    reviewed_geometry_blob = "60547372ddccf9ad4f36933027951ee83c67338b"
    geometry_blob = subprocess.check_output(
        ["git", "hash-object", "Sources/Core/DisplayPreviewDimensions.swift"], cwd=ROOT, text=True).strip()
    require(geometry_blob == reviewed_geometry_blob, "Geometry does not match the reviewed app-local blob")
    print("Verified exact standalone tree, source/project allowlist, and reviewed geometry blob.")

def verify_ipa(path):
    base = "Payload/SwissKnifeSafePreview.app/"
    allowed = {"Payload/", base, base + "Info.plist", base + "PkgInfo", base + "SwissKnifeSafePreview"}
    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        require(len(names) == len(set(names)), "Duplicate ZIP entries")
        require(set(names) <= allowed, f"Unexpected IPA entries: {set(names)-allowed}")
        require({base + "Info.plist", base + "SwissKnifeSafePreview"} <= set(names), "App payload incomplete")
        for entry in archive.infolist():
            require(not stat.S_ISLNK(entry.external_attr >> 16), "Unexpected symbolic link")
        require(archive.testzip() is None, "Damaged IPA")
        info = plistlib.loads(archive.read(base + "Info.plist"))
        require(info.get("CFBundleIdentifier") == "dev.yukinine.swissknife.safepreview", "Unexpected bundle")
        require(info.get("CFBundleExecutable") == "SwissKnifeSafePreview", "Unexpected executable")
        require(info.get("CFBundleShortVersionString") == "3.0" and info.get("CFBundleVersion") == "3",
                "Unexpected app version")
        require("iPhoneOS" in info.get("CFBundleSupportedPlatforms", []), "Not an iPhoneOS build")
        require(not any(k.endswith("UsageDescription") for k in info), "Unexpected permissions")
        for key in ("UIBackgroundModes", "CFBundleURLTypes", "NSAppTransportSecurity"):
            require(key not in info, "Unexpected capability " + key)
        print("Verified unsigned IPA payload: " + ", ".join(sorted(names)))

def verify_libraries(path):
    # Only Apple system framework and runtime linkage is expected. No frameworks
    # or libraries may be bundled in the IPA (checked separately above).
    lines = pathlib.Path(path).read_text().splitlines()[1:]
    libraries = [line.strip().split(" (", 1)[0] for line in lines if line.strip()]
    require(bool(libraries), "No linked libraries reported")
    for library in libraries:
        require(library.startswith(("/System/Library/Frameworks/", "/usr/lib/"))
                or re.fullmatch(r"@rpath/libswift[A-Za-z0-9_]+\.dylib", library),
                "Unexpected linked library: " + library)
        require("/PrivateFrameworks/" not in library, "Private framework")
    print("Verified Apple public system/runtime linkage.")

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--ipa")
    parser.add_argument("--libraries")
    args = parser.parse_args()
    if args.ipa:
        verify_ipa(args.ipa)
    elif args.libraries:
        verify_libraries(args.libraries)
    else:
        verify_tree()
