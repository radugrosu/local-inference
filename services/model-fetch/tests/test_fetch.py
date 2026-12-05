import os
import tempfile
import unittest

from model_fetch import fetch, hf_verify

INV = {"models": {
    "a": {"status": "active", "node": "n1", "source": "hf:org/A-GGUF", "revision": "f" * 40,
          "include": ["A-Q8_0*.gguf", "mtp-A.gguf"]},
    "b": {"status": "draft", "node": "n1", "source": "hf:org/B", "revision": "e" * 40},
    "c": {"status": "active", "node": "n2", "source": "hf:org/C", "revision": "d" * 40},
}}


class Wanted(unittest.TestCase):
    def test_only_active_on_node(self):
        w = fetch.wanted(INV, "n1")
        self.assertEqual([m["name"] for m in w], ["a"])
        self.assertEqual(w[0]["repo"], "org/A-GGUF")

    def test_non_hf_rejected(self):
        with self.assertRaises(ValueError):
            fetch.wanted({"models": {"x": dict(INV["models"]["a"], source="s3:b/x")}}, "n1")

    def test_download_cmd_pins_revision_and_includes(self):
        cmd = fetch.download_cmd("hf", fetch.wanted(INV, "n1")[0], "/m/a")
        self.assertEqual(cmd[:6], ["hf", "download", "org/A-GGUF", "--revision", "f" * 40, "--local-dir"])
        self.assertEqual(cmd[-4:], ["--include", "A-Q8_0*.gguf", "--include", "mtp-A.gguf"])


class Stamps(unittest.TestCase):
    def test_stamp_is_per_revision_and_replaced(self):
        with tempfile.TemporaryDirectory() as d:
            os.makedirs(os.path.join(d, "a"))
            self.assertFalse(fetch.is_verified(d, "a", "r1"))
            fetch.write_stamp(d, "a", "r1")
            self.assertTrue(fetch.is_verified(d, "a", "r1"))
            fetch.write_stamp(d, "a", "r2")
            self.assertFalse(fetch.is_verified(d, "a", "r1"))
            self.assertTrue(fetch.is_verified(d, "a", "r2"))

    def test_stale_dirs_reported(self):
        with tempfile.TemporaryDirectory() as d:
            for n in ("a", "old"):
                os.makedirs(os.path.join(d, n))
            self.assertEqual(fetch.stale(d, ["a"]), ["old"])


class VerifyInclude(unittest.TestCase):
    SIBS = [{"rfilename": "A-Q8_0-00001-of-00002.gguf", "lfs": {"size": 3, "sha256": "x"}},
            {"rfilename": "A-Q8_0-00002-of-00002.gguf", "lfs": {"size": 3, "sha256": "x"}},
            {"rfilename": "A-Q4_0.gguf", "lfs": {"size": 3, "sha256": "x"}},
            {"rfilename": "README.md", "blobId": "y"}]

    def test_only_included_files_are_required(self):
        with tempfile.TemporaryDirectory() as d:
            for n in ("A-Q8_0-00001-of-00002.gguf", "A-Q8_0-00002-of-00002.gguf"):
                with open(os.path.join(d, n), "w") as f:
                    f.write("abc")
            self.assertEqual(hf_verify.verify(d, self.SIBS, full=False, include=["A-Q8_0*.gguf"]), [])
            errs = hf_verify.verify(d, self.SIBS, full=False, include=["A-Q8_0*.gguf", "A-Q4_0.gguf"])
            self.assertEqual(errs, ["missing: A-Q4_0.gguf"])

    def test_include_matching_nothing_is_an_error(self):
        self.assertEqual(hf_verify.verify("/nonexistent", self.SIBS, include=["nope*"]),
                         ["no repo file matches include ['nope*']"])


if __name__ == "__main__":
    unittest.main()
