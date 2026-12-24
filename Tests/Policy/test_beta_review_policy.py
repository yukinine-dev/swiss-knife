import copy
import importlib.util
import pathlib
import unittest

spec = importlib.util.spec_from_file_location("policy", pathlib.Path(__file__).parents[2] / "scripts/beta_review_policy.py")
policy = importlib.util.module_from_spec(spec)
spec.loader.exec_module(policy)
SHA = "a" * 40


class ReviewPolicyTests(unittest.TestCase):
    def setUp(self):
        self.pr = {"state": "open", "draft": False, "base": {"ref": "main"},
                   "head": {"sha": SHA}, "user": {"login": "author"}, "labels": [{"name": "beta-approved"}]}
        self.review = {"id": 1, "state": "APPROVED", "commit_id": SHA, "user": {"login": "reviewer"}}

    def check(self, reviews=None, permission=lambda _: "write"):
        return policy.approved_sha(self.pr, [self.review] if reviews is None else reviews, permission)

    def test_exact_head_independent_approval(self):
        self.assertEqual(self.check(), SHA)

    def test_draft_closed_wrong_base_and_missing_label_rejected(self):
        for mutate in [lambda p: p.update(draft=True), lambda p: p.update(state="closed"),
                       lambda p: p.update(base={"ref": "other"}), lambda p: p.update(labels=[]),
                       lambda p: p["labels"].append({"name": "skip-beta"})]:
            old = copy.deepcopy(self.pr)
            mutate(self.pr)
            with self.assertRaises(ValueError):
                self.check()
            self.pr = old

    def test_self_approval_and_untrusted_reviewer_rejected(self):
        with self.assertRaises(ValueError):
            self.check(permission=lambda _: "read")
        self.review["user"]["login"] = "AUTHOR"
        with self.assertRaises(ValueError):
            self.check()

    def test_new_commit_requires_new_approval(self):
        self.pr["head"]["sha"] = "b" * 40
        with self.assertRaises(ValueError):
            self.check()

    def test_comment_does_not_remove_existing_approval(self):
        comment = dict(self.review, id=2, state="COMMENTED")
        self.assertEqual(self.check([self.review, comment]), SHA)

    def test_dismissal_and_changes_requested_invalidate_approval(self):
        for state in ["DISMISSED", "CHANGES_REQUESTED"]:
            with self.assertRaises(ValueError):
                self.check([self.review, dict(self.review, id=2, state=state)])

    def test_another_trusted_request_for_changes_blocks(self):
        request = dict(self.review, id=2, state="CHANGES_REQUESTED", user={"login": "second"})
        with self.assertRaises(ValueError):
            self.check([self.review, request])

    def test_permission_lookup_failure_is_not_an_approval(self):
        def denied(_):
            raise RuntimeError("permission lookup failed")
        with self.assertRaises(RuntimeError):
            self.check(permission=denied)

    def test_later_approval_resolves_request_for_changes(self):
        request = dict(self.review, state="CHANGES_REQUESTED")
        approval = dict(self.review, id=2)
        self.assertEqual(self.check([approval, request]), SHA)


if __name__ == "__main__":
    unittest.main()
