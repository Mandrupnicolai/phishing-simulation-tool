from __future__ import annotations

import json
import time
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any
from urllib.parse import parse_qs, urlparse

from .storage import Paths, append_jsonl, read_json
from .templates import simple_render


def _now_iso() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%S%z", time.localtime())


class Handler(BaseHTTPRequestHandler):
    server_version = "pstool/0.1"

    def do_GET(self) -> None:  # noqa: N802
        parsed = urlparse(self.path)
        path = parsed.path.rstrip("/") or "/"

        if path == "/":
            return self._handle_index()

        if path.startswith("/t/"):
            token = path.split("/", 2)[2]
            return self._handle_track(token)

        if path.startswith("/landing/"):
            token = path.split("/", 2)[2]
            return self._handle_landing(token)

        if path == "/events":
            return self._handle_events()

        self._send_text(HTTPStatus.NOT_FOUND, "Not found")

    def do_POST(self) -> None:  # noqa: N802
        parsed = urlparse(self.path)
        path = parsed.path.rstrip("/") or "/"

        if path.startswith("/submit/"):
            token = path.split("/", 2)[2]
            return self._handle_submit(token)

        self._send_text(HTTPStatus.NOT_FOUND, "Not found")

    def log_message(self, format: str, *args: Any) -> None:  # noqa: A002
        # Keep output minimal; events are stored in jsonl.
        return

    @property
    def paths(self) -> Paths:
        return self.server.paths  # type: ignore[attr-defined]

    def _tokens(self) -> dict[str, Any]:
        return read_json(self.paths.tokens_json, {})

    def _campaign_dir(self, slug: str) -> Path:
        return self.paths.campaigns_dir / slug

    def _record(self, event: dict[str, Any]) -> None:
        append_jsonl(self.paths.events_jsonl, event)

    def _send_html(self, status: HTTPStatus, html: str) -> None:
        data = html.encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def _send_json(self, status: HTTPStatus, payload: Any) -> None:
        data = json.dumps(payload, ensure_ascii=False, indent=2).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def _send_text(self, status: HTTPStatus, text: str) -> None:
        data = text.encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def _redirect(self, location: str) -> None:
        self.send_response(HTTPStatus.FOUND)
        self.send_header("Location", location)
        self.end_headers()

    def _handle_index(self) -> None:
        tokens = self._tokens()
        event_count = 0
        try:
            with self.paths.events_jsonl.open("r", encoding="utf-8") as f:
                for _ in f:
                    event_count += 1
        except FileNotFoundError:
            pass

        campaigns = sorted([p.name for p in self.paths.campaigns_dir.iterdir() if p.is_dir()])
        html = [
            "<!doctype html><html><head><meta charset='utf-8'/>"
            "<meta name='viewport' content='width=device-width, initial-scale=1'/>"
            "<title>Phishing Simulation Tool</title>"
            "<style>body{font-family:system-ui,Segoe UI,Arial;margin:40px;max-width:920px}"
            "code{background:#f3f3f3;padding:2px 6px;border-radius:6px}"
            ".card{border:1px solid #ddd;border-radius:12px;padding:16px;margin:12px 0}"
            "</style></head><body>"
        ]
        html.append("<h1>Phishing Simulation Tool (local-only)</h1>")
        html.append("<div class='card'>")
        html.append(f"<div><strong>Tokens:</strong> {len(tokens)}</div>")
        html.append(f"<div><strong>Events:</strong> {event_count} (<a href='/events'>view</a>)</div>")
        html.append("</div>")
        html.append("<div class='card'>")
        html.append("<h2>Campaigns</h2>")
        if campaigns:
            html.append("<ul>")
            for slug in campaigns:
                html.append(f"<li><code>{slug}</code></li>")
            html.append("</ul>")
        else:
            html.append("<p>No campaigns yet. Create one with <code>python -m pstool new --name \"...\"</code>.</p>")
        html.append("</div>")
        html.append("</body></html>")
        self._send_html(HTTPStatus.OK, "".join(html))

    def _handle_track(self, token: str) -> None:
        tokens = self._tokens()
        info = tokens.get(token)
        if not info:
            return self._send_text(HTTPStatus.NOT_FOUND, "Unknown token")

        self._record(
            {
                "ts": _now_iso(),
                "type": "click",
                "token": token,
                "campaign": info.get("campaign"),
                "email": info.get("email"),
                "name": info.get("name"),
                "ip": self.client_address[0],
                "ua": self.headers.get("User-Agent", ""),
            }
        )
        self._redirect(f"/landing/{token}")

    def _handle_landing(self, token: str) -> None:
        tokens = self._tokens()
        info = tokens.get(token)
        if not info:
            return self._send_text(HTTPStatus.NOT_FOUND, "Unknown token")

        slug = info.get("campaign", "")
        landing_path = self._campaign_dir(slug) / "landing.html"
        try:
            template = landing_path.read_text(encoding="utf-8")
        except FileNotFoundError:
            return self._send_text(HTTPStatus.NOT_FOUND, "Missing landing.html for campaign")

        html = simple_render(
            template,
            {
                "token": token,
                "email": str(info.get("email", "")),
                "name": str(info.get("name", "")),
            },
        )
        self._send_html(HTTPStatus.OK, html)

    def _handle_submit(self, token: str) -> None:
        tokens = self._tokens()
        info = tokens.get(token)
        if not info:
            return self._send_text(HTTPStatus.NOT_FOUND, "Unknown token")

        length = int(self.headers.get("Content-Length", "0") or "0")
        raw = self.rfile.read(length).decode("utf-8", errors="replace")
        form = {k: v[0] if v else "" for k, v in parse_qs(raw).items()}

        self._record(
            {
                "ts": _now_iso(),
                "type": "submit",
                "token": token,
                "campaign": info.get("campaign"),
                "email": info.get("email"),
                "name": info.get("name"),
                "ip": self.client_address[0],
                "ua": self.headers.get("User-Agent", ""),
                "form": form,
            }
        )

        html = """<!doctype html><html><head><meta charset="utf-8"/>
<meta name="viewport" content="width=device-width, initial-scale=1"/>
<title>Simulation Complete</title>
<style>body{font-family:system-ui,Segoe UI,Arial;margin:40px;max-width:760px}
.card{border:1px solid #ddd;border-radius:12px;padding:18px}
code{background:#f3f3f3;padding:2px 6px;border-radius:6px}</style></head><body>
<div class="card">
<h1>Simulation complete</h1>
<p>This was a local security awareness simulation.</p>
<p>View results at <a href="/">/</a> or via <code>python -m pstool report</code>.</p>
</div></body></html>"""
        self._send_html(HTTPStatus.OK, html)

    def _handle_events(self) -> None:
        events: list[dict[str, Any]] = []
        try:
            with self.paths.events_jsonl.open("r", encoding="utf-8") as f:
                for line in f:
                    line = line.strip()
                    if not line:
                        continue
                    try:
                        events.append(json.loads(line))
                    except json.JSONDecodeError:
                        continue
        except FileNotFoundError:
            pass
        self._send_json(HTTPStatus.OK, {"events": events[-500:]})


def serve(paths: Paths, host: str, port: int) -> None:
    httpd = ThreadingHTTPServer((host, port), Handler)
    httpd.paths = paths  # type: ignore[attr-defined]
    httpd.serve_forever()

