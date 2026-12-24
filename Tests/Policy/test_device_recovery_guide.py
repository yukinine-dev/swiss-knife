"""Static checks for the informational iPhone recovery guide (no device operations)."""
import json
import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).parents[2]
VIEW = ROOT / "Swiss Knife/App/Recovery/AppRecoveryView.swift"
CATALOG = ROOT / "Swiss Knife/Resources/Recovery.xcstrings"
DOC = ROOT / "docs/IPHONE_RECOVERY.md"


class DeviceRecoveryGuideTests(unittest.TestCase):
    def setUp(self):
        self.view = VIEW.read_text(encoding="utf-8")
        self.guide = self.view.split("private struct DeviceRecoveryGuideView: View {", 1)[1].split(
            "private enum RecoveryConfirmation", 1
        )[0]
        self.catalog = json.loads(CATALOG.read_text(encoding="utf-8"))["strings"]
        self.doc = DOC.read_text(encoding="utf-8")

    def test_informational_guide_is_linked_from_recovery(self):
        self.assertIn('NavigationLink(RecoveryText.text("deviceGuideOpen"), destination: DeviceRecoveryGuideView())',
                      self.view)
        # Keep this screen informational: no operation buttons, coordinator,
        # lifecycle effects, timers, or calls to start/restore/reset a session.
        for marker in ("Button(", "Button {", "AppSafetyCoordinator", "@State", ".task", ".onAppear",
                       "startNormalSession", "restoreDraft", "resetJournal"):
            self.assertNotIn(marker, self.guide)

    def test_all_guide_text_is_localized_and_apple_links_are_fixed(self):
        for key in re.findall(r'RecoveryText\.text\("([^"]+)"\)', self.guide):
            for language in ("ru", "en"):
                self.assertTrue(self.catalog[key]["localizations"][language]["stringUnit"]["value"].strip())
        paths = set(re.findall(r'appleURL\("([^"]+)"\)', self.guide))
        self.assertEqual(paths, {"118426", "guide/iphone/iph8903c3ee6/ios", "116940", "118106", "108969"})
        self.assertIn('https://support.apple.com/', self.guide)
        self.assertIn('https://support.apple.com/contact', self.guide)
        self.assertNotIn('http://', self.guide)

    def test_external_guide_is_linked_and_contains_official_sources(self):
        self.assertIn("(docs/IPHONE_RECOVERY.md)", (ROOT / "README.md").read_text(encoding="utf-8"))
        for locale in ("ru-ru", "en-us"):
            for path in ("118426", "guide/iphone/iph8903c3ee6/ios", "116940", "118106", "108969"):
                self.assertIn(f"https://support.apple.com/{locale}/{path}", self.doc)
        self.assertIn("https://support.apple.com/contact", self.doc)


if __name__ == "__main__":
    unittest.main()
