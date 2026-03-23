from __future__ import annotations

import argparse
import csv
import re
import time
import uuid
from email.message import EmailMessage
from email.policy import SMTP
from pathlib import Path

from .storage import default_paths, ensure_dirs, read_json, write_json
from .templates import DEFAULT_BODY_HTML, DEFAULT_LANDING_HTML, DEFAULT_SUBJECT, simple_render
from .server import serve


def _now_iso() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%S%z", time.localtime())


def _slugify(name: str) -> str:
    slug = re.sub(r"[^a-z0-9]+", "-", name.strip().lower())
    slug = re.sub(r"-+", "-", slug).strip("-")
    return slug or "campaign"


def _root_from_cwd() -> Path:
    return Path.cwd()


def cmd_init(args: argparse.Namespace) -> int:
    paths = default_paths(_root_from_cwd())
    ensure_dirs(paths)
    config = read_json(
        paths.config,
        {
            "base_url": "http://localhost:8080",
            "host": "127.0.0.1",
            "port": 8080,
        },
    )
    write_json(paths.config, config)
    print(f"Initialized: {paths.root}")
    return 0


def cmd_new(args: argparse.Namespace) -> int:
    paths = default_paths(_root_from_cwd())
    ensure_dirs(paths)
    slug = args.slug or _slugify(args.name)
    campaign_dir = paths.campaigns_dir / slug
    campaign_dir.mkdir(parents=True, exist_ok=True)

    meta = {"name": args.name, "slug": slug, "created_at": _now_iso()}
    write_json(campaign_dir / "meta.json", meta)

    subject_path = campaign_dir / "email_subject.txt"
    body_path = campaign_dir / "email_body.html"
    landing_path = campaign_dir / "landing.html"

    if not subject_path.exists():
        subject_path.write_text(DEFAULT_SUBJECT + "\n", encoding="utf-8")
    if not body_path.exists():
        body_path.write_text(DEFAULT_BODY_HTML, encoding="utf-8")
    if not landing_path.exists():
        landing_path.write_text(DEFAULT_LANDING_HTML, encoding="utf-8")

    print(f"Created/updated campaign: {slug}")
    return 0


def _load_recipients(csv_path: Path) -> list[dict[str, str]]:
    with csv_path.open("r", encoding="utf-8-sig", newline="") as f:
        reader = csv.DictReader(f)
        rows: list[dict[str, str]] = []
        for row in reader:
            email = (row.get("email") or "").strip()
            name = (row.get("name") or "").strip()
            if not email:
                continue
            rows.append({"email": email, "name": name})
        return rows


def cmd_build(args: argparse.Namespace) -> int:
    paths = default_paths(_root_from_cwd())
    ensure_dirs(paths)
    config = read_json(paths.config, {"base_url": "http://localhost:8080"})
    base_url = str(config.get("base_url") or "http://localhost:8080").rstrip("/")

    campaign_dir = paths.campaigns_dir / args.campaign
    if not campaign_dir.exists():
        raise SystemExit(f"Campaign not found: {args.campaign}")

    subject = (campaign_dir / "email_subject.txt").read_text(encoding="utf-8").strip()
    body_template = (campaign_dir / "email_body.html").read_text(encoding="utf-8")

    recipients_path = Path(args.recipients)
    recipients = _load_recipients(recipients_path)
    if not recipients:
        raise SystemExit("No recipients found in CSV (expected headers: email,name)")

    tokens = read_json(paths.tokens_json, {})
    out_dir = paths.out_dir / args.campaign
    out_dir.mkdir(parents=True, exist_ok=True)

    created = 0
    for recipient in recipients:
        token = uuid.uuid4().hex
        tokens[token] = {
            "campaign": args.campaign,
            "email": recipient["email"],
            "name": recipient.get("name", ""),
            "created_at": _now_iso(),
        }

        track_url = f"{base_url}/t/{token}"
        body_html = simple_render(
            body_template,
            {"name": recipient.get("name") or recipient["email"], "track_url": track_url},
        )

        msg = EmailMessage(policy=SMTP)
        msg["Subject"] = subject
        msg["To"] = recipient["email"]
        msg["From"] = args.from_addr
        msg.set_content("This message contains an HTML part.")
        msg.add_alternative(body_html, subtype="html")

        filename = re.sub(r"[^a-zA-Z0-9._-]+", "_", recipient["email"]) + ".eml"
        (out_dir / filename).write_bytes(msg.as_bytes())
        created += 1

    write_json(paths.tokens_json, tokens)
    print(f"Wrote {created} .eml files to: {out_dir}")
    print(f"Tokens stored in: {paths.tokens_json}")
    return 0


def cmd_serve(args: argparse.Namespace) -> int:
    paths = default_paths(_root_from_cwd())
    ensure_dirs(paths)
    config = read_json(paths.config, {})
    host = args.host or str(config.get("host") or "127.0.0.1")
    port = int(args.port or config.get("port") or 8080)

    print(f"Serving on http://{host}:{port}/")
    print("Press Ctrl+C to stop.")
    try:
        serve(paths, host=host, port=port)
    except KeyboardInterrupt:
        return 0
    return 0


def cmd_report(args: argparse.Namespace) -> int:
    paths = default_paths(_root_from_cwd())
    ensure_dirs(paths)
    events_path = paths.events_jsonl
    if not events_path.exists():
        print("No events recorded yet.")
        return 0

    clicks: dict[str, int] = {}
    submits: dict[str, int] = {}
    total = 0
    for line in events_path.read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        total += 1
        try:
            evt = __import__("json").loads(line)
        except Exception:
            continue
        key = f"{evt.get('campaign','?')}::{evt.get('email','?')}"
        if evt.get("type") == "click":
            clicks[key] = clicks.get(key, 0) + 1
        if evt.get("type") == "submit":
            submits[key] = submits.get(key, 0) + 1

    print(f"Events: {total}")
    print(f"Unique clickers: {len(clicks)}")
    print(f"Unique submitters: {len(submits)}")

    if args.verbose:
        print("\nTop clickers:")
        for k, v in sorted(clicks.items(), key=lambda kv: kv[1], reverse=True)[:25]:
            print(f"  {v:>3}  {k}")
        print("\nTop submitters:")
        for k, v in sorted(submits.items(), key=lambda kv: kv[1], reverse=True)[:25]:
            print(f"  {v:>3}  {k}")
    return 0


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(prog="pstool", description="Local-only phishing awareness simulation tool")
    sub = p.add_subparsers(dest="cmd", required=True)

    sp = sub.add_parser("init", help="Initialize folders and config")
    sp.set_defaults(func=cmd_init)

    sp = sub.add_parser("new", help="Create a new campaign template")
    sp.add_argument("--name", required=True, help="Campaign display name")
    sp.add_argument("--slug", help="Campaign slug (folder name); default is derived from name")
    sp.set_defaults(func=cmd_new)

    sp = sub.add_parser("build", help="Generate .eml files and tracking tokens")
    sp.add_argument("--campaign", required=True, help="Campaign slug (folder name)")
    sp.add_argument("--recipients", required=True, help="CSV with headers: email,name")
    sp.add_argument("--from", dest="from_addr", default="training@example.test", help="From address used in .eml")
    sp.set_defaults(func=cmd_build)

    sp = sub.add_parser("serve", help="Run local tracking server")
    sp.add_argument("--host", default=None, help="Bind host (default from config or 127.0.0.1)")
    sp.add_argument("--port", type=int, default=None, help="Bind port (default from config or 8080)")
    sp.set_defaults(func=cmd_serve)

    sp = sub.add_parser("report", help="Summarize recorded events")
    sp.add_argument("--verbose", action="store_true", help="Print per-recipient counts")
    sp.set_defaults(func=cmd_report)

    return p


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    return int(args.func(args))

