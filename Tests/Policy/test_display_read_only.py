"""Source-level guard against accidentally reintroducing display mutations.

This checks the display feature only; it is not proof about arbitrary file
manager actions or native code elsewhere in the app.
"""
from pathlib import Path
import json
import unittest

ROOT = Path(__file__).resolve().parents[2]


class DisplayReadOnlyPolicyTests(unittest.TestCase):
    def test_feature_manager_has_no_system_mutation_implementation(self):
        manager = (ROOT / "Swiss Knife/Features/Resolution/ResolutionManager.swift").read_text()
        body = manager.split("nonisolated final class ResolutionManager", 1)[1]
        for forbidden in (
            "Hotd0gEngine", "CFPreferences", "withPreferencesAccess",
            "crashService", "killProcess", ".write(to:", ".removeItem(",
            ".createDirectory(", ".respring(",
        ):
            with self.subTest(forbidden=forbidden):
                self.assertNotIn(forbidden, body)
        self.assertGreaterEqual(
            body.count("throw ResolutionManagerError.independentRecoveryUnavailable"), 4
        )

    def test_view_cannot_call_system_display_operations(self):
        view = (ROOT / "Swiss Knife/Features/Resolution/ResolutionView.swift").read_text()
        for forbidden in (
            ".setResolution(", ".resetResolution(", ".restoreOriginal(",
            ".applyDisplayStack(", ".flushPreferencesCache(", ".currentOverride(",
            ".respring(", "showApplyConfirmation", "showResetConfirmation",
        ):
            with self.subTest(forbidden=forbidden):
                self.assertNotIn(forbidden, view)
        self.assertIn("backupForExport()", view)
        self.assertIn("backupInspection", view)

    def test_preview_keeps_candidate_local_and_does_not_apply_to_system(self):
        view = (ROOT / "Swiss Knife/Features/Resolution/ResolutionView.swift").read_text()
        self.assertIn("@State private var widthText", view)
        self.assertIn("@State private var heightText", view)
        self.assertIn("DisplayPreviewDimensions(widthText:", view)
        self.assertIn("displayPreviewSystemApplyBlocked", view)
        for forbidden in ("UserDefaults.standard.set", ".write(to:", ".applyChanges(", "UIApplication.shared", ".nativeBounds ="):
            with self.subTest(forbidden=forbidden):
                self.assertNotIn(forbidden, view)
        geometry = (ROOT / "Swiss Knife/Core/Safety/DisplayPreviewDimensions.swift").read_text()
        for forbidden in ("UIKit", "UIScreen", "FileManager", "UserDefaults", "ResolutionManager"):
            with self.subTest(forbidden=forbidden):
                self.assertNotIn(forbidden, geometry)

    def test_full_screen_preview_is_only_bounded_synthetic_drawing(self):
        view = (ROOT / "Swiss Knife/Features/Resolution/ResolutionView.swift").read_text()
        self.assertIn(".fullScreenCover(isPresented: $fullScreenPreview)", view)
        self.assertIn("DisplayHomeLayout(model:", view)
        self.assertIn("DisplayPhoneModel.allCases", view)
        self.assertIn("displayPreviewFitClipping", view)
        self.assertIn("displayPreviewFitAll", view)
        preview = view.split("private struct DisplayHomePreviewPanel", 1)[1].split(
            "nonisolated struct DisplayBackupDocument", 1
        )[0]
        self.assertIn("Canvas { context, canvasSize in", preview)
        self.assertIn("layout.drawing(maxWidth:", preview)
        self.assertIn("displayPreviewSystemApplyBlocked", preview)
        self.assertIn("displayPreviewDisclaimer", preview)
        self.assertIn("displayHomeShortWarning", preview)
        self.assertIn("DisplayHomeCanvas(layout:", preview)
        self.assertIn("sample.stroke", preview)
        for forbidden in ("ResolutionManager", "SwissKnifeManager", "UIScreen", "FileManager",
                          "UserDefaults", "UIGraphics", "UIImage", ".write(to:", ".applyChanges("):
            self.assertNotIn(forbidden, preview)

    def test_full_screen_preview_messages_are_localized_and_do_not_claim_safety(self):
        strings = json.loads((ROOT / "Swiss Knife/Resources/Recovery.xcstrings").read_text())["strings"]
        for key in ("displayPreviewFullScreen", "displayHomeModel", "displayHomeModelReference",
                    "displayHomeModelDisclaimer", "displayHomeBefore", "displayHomeAfter",
                    "displayHomeHalf", "displayHomeAppleSpecs", "displayHomeShortWarning",
                    "displayPreviewCompare", "displayPreviewRelativeSize", "displayPreviewFullyVisible",
                    "displayPreviewPartial", "displayPreviewOutside", "displayPreviewFitClipping",
                    "displayPreviewFitAll", "displayPreviewDisclaimer", "displayPreviewApproximate",
                    *[f"displayHomeIcon{i}" for i in range(20)]):
            for language in ("ru", "en"):
                self.assertTrue(strings[key]["localizations"][language]["stringUnit"]["value"].strip())
        self.assertIn("не может предсказать чёрный экран",
                      strings["displayPreviewDisclaimer"]["localizations"]["ru"]["stringUnit"]["value"])
        self.assertIn("cannot predict a black screen",
                      strings["displayPreviewDisclaimer"]["localizations"]["en"]["stringUnit"]["value"])
        self.assertIn("not an iOS safety check",
                      strings["displayPreviewFitAll"]["localizations"]["en"]["stringUnit"]["value"])

    def test_admission_has_no_configuration_override(self):
        admission = (ROOT / "Swiss Knife/Core/Safety/DisplayChangeAdmission.swift").read_text()
        self.assertIn("static var isAvailable: Bool { false }", admission)
        self.assertIn("throw Failure.independentRecoveryUnavailable", admission)
        self.assertNotIn("UserDefaults", admission)


if __name__ == "__main__":
    unittest.main()
