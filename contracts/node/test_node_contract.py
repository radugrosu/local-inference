"""Node contract tests (stdlib only). Skipped unless NODE_BASE_URL and NODE_MODEL are set."""
import json
import os
import unittest
import urllib.request

BASE = os.environ.get("NODE_BASE_URL", "").rstrip("/")
MODEL = os.environ.get("NODE_MODEL", "")
TIMEOUT = float(os.environ.get("NODE_TIMEOUT_S", "300"))


def _request(path, body=None):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(BASE + path, data=data,
                                 headers={"Content-Type": "application/json"})
    return urllib.request.urlopen(req, timeout=TIMEOUT)


@unittest.skipUnless(BASE and MODEL, "set NODE_BASE_URL and NODE_MODEL")
class NodeContract(unittest.TestCase):
    def test_models_listed(self):
        with _request("/models") as r:
            ids = [m["id"] for m in json.load(r)["data"]]
        self.assertIn(MODEL, ids)

    def test_chat_completion(self):
        # Room for reasoning models, which think (reasoning_content) before answering (content);
        # with a small budget the thinking uses it all and content is empty.
        with _request("/chat/completions", {
            "model": MODEL, "max_tokens": 512,
            "messages": [{"role": "user", "content": "Reply with the single word: pong"}],
        }) as r:
            out = json.load(r)
        self.assertTrue(out["choices"][0]["message"].get("content"))
        self.assertGreater(out["usage"]["prompt_tokens"], 0)
        self.assertGreater(out["usage"]["completion_tokens"], 0)

    def test_streaming_usage(self):
        usage, chunks = None, 0
        with _request("/chat/completions", {
            "model": MODEL, "max_tokens": 20, "stream": True,
            "stream_options": {"include_usage": True},
            "messages": [{"role": "user", "content": "Count from 1 to 5."}],
        }) as r:
            for raw in r:
                line = raw.decode().strip()
                if not line.startswith("data:") or line == "data: [DONE]":
                    continue
                chunk = json.loads(line[len("data:"):])
                chunks += 1
                usage = chunk.get("usage") or usage
        self.assertGreater(chunks, 1)
        self.assertIsNotNone(usage, "no usage in stream (include_usage not honoured)")
        self.assertGreater(usage["completion_tokens"], 0)

    def test_tool_call(self):
        with _request("/chat/completions", {
            "model": MODEL, "max_tokens": 200,
            "messages": [{"role": "user", "content": "Read the file src/main.py using the tool."}],
            "tools": [{
                "type": "function",
                "function": {
                    "name": "read_file",
                    "description": "Read a file from the repository",
                    "parameters": {"type": "object", "properties": {"path": {"type": "string"}},
                                   "required": ["path"]},
                },
            }],
        }) as r:
            msg = json.load(r)["choices"][0]["message"]
        calls = msg.get("tool_calls") or []
        self.assertTrue(calls, f"no tool_calls; content was: {msg.get('content')!r}")
        args = json.loads(calls[0]["function"]["arguments"])
        self.assertEqual(calls[0]["function"]["name"], "read_file")
        self.assertIn("path", args)


    def test_metrics(self):
        root = BASE[: -len("/v1")] if BASE.endswith("/v1") else BASE
        with urllib.request.urlopen(root + "/metrics", timeout=TIMEOUT) as r:
            body = r.read().decode()
        self.assertIn("# TYPE", body)


if __name__ == "__main__":
    unittest.main()
