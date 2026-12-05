import copy
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(__file__))
from check_inventory import validate  # noqa: E402

BASE = {
    "nodes": {
        "n1": {
            "memory_gb": 256,
            "disk_available_gb": 900,
            "max_experimental_models": 1,
            "memory_budget_gb": {"os": 16, "models": 200},
            "disk_budget_gb": {"os": 100, "models": 500},
        }
    },
    "teams": {"t": {"profile": "standard", "members": ["a@x"]}},
    "profiles": {"standard": {"allowed_aliases": ["coder"]}},
    "models": {
        "m1": {
            "status": "active",
            "node": "n1",
            "engine": "lmstudio",
            "format": "mlx",
            "source": "hf:org/model",
            "revision": "a" * 40,
            "engine_model_id": "org/model",
            "aliases": ["coder"],
            "disk_gb": 40,
            "memory": {"weights_gb": 40, "kv_budget_gb": 20},
            "license": "apache-2.0",
        }
    },
}


def errors_of(inv):
    return validate(inv)[0]


class ValidateTest(unittest.TestCase):
    def test_valid_inventory(self):
        self.assertEqual(errors_of(BASE), [])

    def test_memory_budget_exceeds_hardware(self):
        inv = copy.deepcopy(BASE)
        inv["nodes"]["n1"]["memory_budget_gb"]["models"] = 300
        self.assertTrue(any("memory budget" in e for e in errors_of(inv)))

    def test_active_models_exceed_memory_budget(self):
        inv = copy.deepcopy(BASE)
        inv["models"]["m1"]["memory"]["weights_gb"] = 190
        self.assertTrue(any("active models need" in e for e in errors_of(inv)))

    def test_unpinned_revision_rejected(self):
        inv = copy.deepcopy(BASE)
        inv["models"]["m1"]["revision"] = "main"
        self.assertTrue(any("revision" in e for e in errors_of(inv)))

    def test_pickle_format_rejected(self):
        inv = copy.deepcopy(BASE)
        inv["models"]["m1"]["format"] = "pickle"
        self.assertTrue(any("format" in e for e in errors_of(inv)))

    def test_duplicate_alias_rejected(self):
        inv = copy.deepcopy(BASE)
        inv["models"]["m2"] = copy.deepcopy(inv["models"]["m1"])
        self.assertTrue(any("already used" in e for e in errors_of(inv)))

    def test_draft_may_have_placeholders(self):
        inv = copy.deepcopy(BASE)
        inv["models"]["m1"].update(
            status="draft", revision="CHANGEME", source="CHANGEME"
        )
        self.assertEqual(errors_of(inv), [])

    def test_too_many_experimental_models(self):
        inv = copy.deepcopy(BASE)
        for i in (2, 3):
            m = copy.deepcopy(inv["models"]["m1"])
            m.update(aliases=[f"exp-{i}"], disk_gb=1)
            m["memory"] = {"weights_gb": 1, "kv_budget_gb": 1}
            inv["models"][f"m{i}"] = m
        self.assertTrue(any("experimental" in e for e in errors_of(inv)))

    def test_unknown_profile(self):
        inv = copy.deepcopy(BASE)
        inv["teams"]["t"]["profile"] = "nope"
        self.assertTrue(any("unknown profile" in e for e in errors_of(inv)))


class LicenseAndFiles(unittest.TestCase):
    def test_active_model_needs_license(self):
        inv = copy.deepcopy(BASE)
        del inv["models"]["m1"]["license"]
        self.assertTrue(any("license missing" in e for e in errors_of(inv)))

    def test_active_gguf_needs_include(self):
        inv = copy.deepcopy(BASE)
        inv["models"]["m1"]["format"] = "gguf"
        self.assertTrue(any("include" in e for e in errors_of(inv)))
        inv["models"]["m1"]["include"] = ["model-Q8_0*.gguf"]
        self.assertTrue(any("model_file" in e for e in errors_of(inv)))
        inv["models"]["m1"]["model_file"] = "other.gguf"
        self.assertTrue(any("not covered" in e for e in errors_of(inv)))
        inv["models"]["m1"]["model_file"] = "model-Q8_0-00001-of-00002.gguf"
        self.assertEqual(errors_of(inv), [])


if __name__ == "__main__":
    unittest.main()
