import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "litellm"))
from platform_events import inference_request_event, to_otlp_logs  # noqa: E402


class EventTest(unittest.TestCase):
    def make(self, **overrides):
        args = dict(
            tags={"user": "ana@example.com", "team": "pilot", "model_alias": "coder"},
            request_model="coder", response_model="qwen-x", input_tokens=1200,
            output_tokens=80, start_s=100.0, end_s=102.5, first_token_s=100.4, status="ok",
        )
        args.update(overrides)
        return inference_request_event(**args)

    def test_fields(self):
        e = self.make()
        self.assertEqual(e["gen_ai.usage.input_tokens"], 1200)
        self.assertEqual(e["platform.duration_ms"], 2500)
        self.assertEqual(e["platform.ttft_ms"], 400)
        self.assertEqual(e["platform.user"], "ana@example.com")
        self.assertNotIn("error.type", e)

    def test_optional_fields_omitted(self):
        e = self.make(input_tokens=None, first_token_s=None, response_model=None)
        for k in ("gen_ai.usage.input_tokens", "platform.ttft_ms", "gen_ai.response.model"):
            self.assertNotIn(k, e)

    def test_ttft_only_when_streamed(self):
        self.assertEqual(self.make(stream=True)["platform.ttft_ms"], 400)
        self.assertTrue(self.make(stream=True)["platform.stream"])
        e = self.make(stream=False)
        self.assertNotIn("platform.ttft_ms", e)
        self.assertFalse(e["platform.stream"])

    def test_no_content_fields(self):
        for k in self.make():
            self.assertNotIn("prompt", k)
            self.assertNotIn("completion", k)

    def test_otlp_encoding(self):
        payload = to_otlp_logs(self.make(), now_s=1.0)
        rec = payload["resourceLogs"][0]["scopeLogs"][0]["logRecords"][0]
        self.assertEqual(rec["timeUnixNano"], "1000000000")
        attrs = {a["key"]: a["value"] for a in rec["attributes"]}
        self.assertEqual(attrs["gen_ai.usage.input_tokens"], {"intValue": "1200"})
        self.assertEqual(attrs["platform.team"], {"stringValue": "pilot"})


if __name__ == "__main__":
    unittest.main()
