import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from policy_service.decide import Policy, Request  # noqa: E402

INVENTORY = {
    "teams": {"pilot": {"tier": "M", "profile": "standard", "members": ["Ana@Example.com"]}},
    "profiles": {"standard": {"allowed_aliases": ["coder", "exp-*"]}},
    "models": {
        "m1": {"status": "active", "node": "mac-a", "aliases": ["coder"]},
        "m2": {"status": "active", "node": "mac-a", "aliases": ["exp-big"]},
        "m3": {"status": "draft", "node": "mac-a", "aliases": ["exp-draft"]},
        "m4": {"status": "active", "node": "mac-b", "aliases": ["exp-elsewhere"]},
    },
}


class DecideTest(unittest.TestCase):
    def setUp(self):
        self.policy = Policy(INVENTORY, node="mac-a")

    def test_member_allowed_with_tags(self):
        d = self.policy.decide(Request(login="ana@example.com", alias="coder", repo="org/r"))
        self.assertTrue(d.allow, d.reason)
        self.assertEqual(d.tags["team"], "pilot")
        self.assertEqual(d.tags["repo"], "org/r")
        self.assertEqual(d.tags["user"], "ana@example.com")

    def test_member_check(self):
        m = self.policy.member("ANA@example.com")
        self.assertTrue(m.allow)
        self.assertEqual(m.tags, {"user": "ana@example.com", "team": "pilot"})
        self.assertFalse(self.policy.member("bob@example.com").allow)
        self.assertFalse(self.policy.member(None).allow)
        self.assertFalse(self.policy.member("").allow)

    def test_missing_identity_denied(self):
        d = self.policy.decide(Request(login=None, alias="coder"))
        self.assertFalse(d.allow)
        self.assertIn("identity", d.reason)

    def test_non_member_denied(self):
        self.assertFalse(self.policy.decide(Request(login="bob@example.com", alias="coder")).allow)

    def test_alias_not_in_profile_denied(self):
        self.assertFalse(self.policy.decide(Request(login="ana@example.com", alias="claude")).allow)

    def test_glob_alias_allowed(self):
        self.assertTrue(self.policy.decide(Request(login="ana@example.com", alias="exp-big")).allow)

    def test_draft_or_other_node_alias_denied(self):
        for alias in ("exp-draft", "exp-elsewhere"):
            d = self.policy.decide(Request(login="ana@example.com", alias=alias))
            self.assertFalse(d.allow, alias)
            self.assertIn("not served", d.reason)


if __name__ == "__main__":
    unittest.main()
