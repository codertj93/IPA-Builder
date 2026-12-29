"""只监听 IPv4 回环，拒绝凭据；响应固定为合成平台结果。"""
from __future__ import annotations
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import json
import sys
from typing import Union


class Fixture(BaseHTTPRequestHandler):
    """每个测试进程独立计数，模拟明确拒绝、断线与处理成功。"""

    attempts: dict[str, int] = {}

    def log_message(self, format: str, *args: Union[str, int]) -> None:
        return

    def do_POST(self) -> None:
        if self.headers.get("Authorization") or self.path not in ("/a", "/b", "/c", "/new", "/unknown", "/existing", "/review"):
            self.send_error(400)
            return
        count = self.attempts.get(self.path, 0) + 1
        self.attempts[self.path] = count
        if self.path == "/c":
            self.close_connection = True
            return
        if self.path == "/review":
            self.send_response(409)
        else:
            self.send_response(403 if self.path == "/b" and count == 1 else 204)
        self.end_headers()

    def do_GET(self) -> None:
        if self.headers.get("Authorization"):
            self.send_error(400)
            return
        if self.path == "/unknown":
            self.send_error(503)
            return
        if self.path in ("/new", "/existing", "/existing?page=2"):
            linked = self.path == "/existing?page=2" or self.attempts.get("/new", 0) > 0
            item = {"type": "builds", "id": "00000000-0000-0000-0000-000000000001"}
            links = {}
            if self.path == "/existing":
                links["next"] = f"http://127.0.0.1:{self.server.server_port}/existing?page=2"
            self.send_response(200)
            self.end_headers()
            self.wfile.write(json.dumps({"data": [item] if linked else [], "links": links}).encode("ascii"))
            return
        if self.path != "/counts":
            self.send_error(400)
            return
        self.send_response(200)
        self.end_headers()
        self.wfile.write(json.dumps(self.attempts).encode("ascii"))


with HTTPServer(("127.0.0.1", 0), Fixture) as server:
    Path(sys.argv[1]).write_text(str(server.server_port), encoding="ascii")
    server.serve_forever()
