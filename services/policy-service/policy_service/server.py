"""Minimal HTTP server around Policy (stdlib only).

    POST /v1/decide   {"login": "...", "alias": "coder", "repo": "...", "task_class": "..."}
                      -> {"allow": true, "reason": "", "tags": {...}}
    POST /v1/member   {"login": "..."} -> {"allow": true, "reason": "", "tags": {"user", "team"}}
    GET  /healthz

Env: INVENTORY_JSON (path), POLICY_NODE (default mac-a), POLICY_HOST (127.0.0.1), POLICY_PORT (4010)
"""
import json
import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from .decide import Policy, Request


def make_handler(policy: Policy):
    class Handler(BaseHTTPRequestHandler):
        def _send(self, status: int, body: dict) -> None:
            data = json.dumps(body).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def do_GET(self):  # noqa: N802
            if self.path == "/healthz":
                self._send(200, {"ok": True})
            else:
                self._send(404, {"error": "not found"})

        def do_POST(self):  # noqa: N802
            if self.path not in ("/v1/decide", "/v1/member"):
                self._send(404, {"error": "not found"})
                return
            try:
                length = int(self.headers.get("Content-Length", "0"))
                body = json.loads(self.rfile.read(length) or b"{}")
                if self.path == "/v1/member":
                    self._send(200, policy.member(body.get("login")).to_dict())
                    return
                req = Request(
                    login=body.get("login"),
                    alias=str(body.get("alias", "")),
                    repo=body.get("repo"),
                    task_class=body.get("task_class"),
                )
            except (ValueError, TypeError) as e:
                self._send(400, {"error": f"bad request: {e}"})
                return
            self._send(200, policy.decide(req).to_dict())

        def log_message(self, fmt, *args):  # keep request content out of logs
            pass

    return Handler


def main() -> None:
    with open(os.environ["INVENTORY_JSON"]) as f:
        inventory = json.load(f)
    policy = Policy(inventory, node=os.environ.get("POLICY_NODE", "mac-a"))
    host = os.environ.get("POLICY_HOST", "127.0.0.1")
    port = int(os.environ.get("POLICY_PORT", "4010"))
    ThreadingHTTPServer((host, port), make_handler(policy)).serve_forever()


if __name__ == "__main__":
    main()
