#!/usr/bin/env python3
"""Inventory candidate Swift write/copy/delete sites for review, not a proof of coverage."""
import json
import pathlib
import re

ROOT = pathlib.Path(__file__).resolve().parents[1]
PATTERN = re.compile(r"\b(write|removeItem|copyItem|moveItem|replaceItemAt|createFile|setAttributes|overwriteSystemFile|vfswrite|setplistvalue)\s*\(")


def inventory():
    sites = []
    for path in sorted((ROOT / "Swiss Knife").rglob("*.swift")):
        if "Vendor" in path.parts or "Exploits" in path.parts or "Engines" in path.parts:
            continue
        for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            for match in PATTERN.finditer(line):
                sites.append({"file": str(path.relative_to(ROOT)), "line": number, "operation": match.group(1)})
    return {"scope": "Candidate Swift filesystem calls in app, core, and feature code. Vendor, exploit engines, C/ObjC/FFI and indirect calls are excluded. This is not a complete runtime write graph.", "sites": sites}


if __name__ == "__main__":
    print(json.dumps(inventory(), ensure_ascii=False, indent=2))
