#!/usr/bin/env python3
"""Stub judge for smoke-testing the guard's judge path offline.

Speaks safeagents' judge contract: POST {url}/chat/completions -> an
OpenAI-style completion whose message content is JSON
{"verdict": "allow"|"block", "reason": ...}.

STUB_VERDICT env: "block" (default), "allow", or "error" (HTTP 500, to
exercise --judge-fail-closed). Stdlib only.
"""
from __future__ import annotations

import json
import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = int(os.environ.get("PORT", "9001"))
VERDICT = os.environ.get("STUB_VERDICT", "block")


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):  # quiet; compose logs stay readable
        pass

    def _json(self, code: int, obj: dict) -> None:
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):  # noqa: N802
        if not self.path.endswith("/chat/completions"):
            return self._json(404, {"error": {"message": "stub serves */chat/completions only", "type": "stub"}})
        req = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
        if VERDICT == "error":
            return self._json(500, {"error": {"message": "stub judge configured to error", "type": "stub"}})
        content = json.dumps({"verdict": VERDICT, "reason": f"stub judge verdict={VERDICT}"})
        self._json(200, {
            "id": "chatcmpl-stubjudge",
            "object": "chat.completion",
            "model": req.get("model") or "stub-judge",
            "choices": [{
                "index": 0,
                "finish_reason": "stop",
                "message": {"role": "assistant", "content": content},
            }],
        })


def main() -> None:
    print(f"stub judge listening on :{PORT} (verdict={VERDICT})", flush=True)
    ThreadingHTTPServer(("0.0.0.0", PORT), Handler).serve_forever()


if __name__ == "__main__":
    main()