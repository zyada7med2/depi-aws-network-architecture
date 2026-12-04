#!/usr/bin/env python3
"""DEPI demo service: a real HTML site backed by RDS PostgreSQL."""
import html
import json
import os
import traceback
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

import psycopg2

DB = dict(
    host=os.environ["DB_HOST"],
    port=os.environ.get("DB_PORT", "5432"),
    dbname=os.environ.get("DB_NAME", "appdb"),
    user=os.environ["DB_USER"],
    password=os.environ["DB_PASS"],
    connect_timeout=5,
)


def connect():
    return psycopg2.connect(**DB)


def init_schema():
    with connect() as conn, conn.cursor() as cur:
        cur.execute(
            """CREATE TABLE IF NOT EXISTS page_visits (
                   id        BIGSERIAL PRIMARY KEY,
                   path      TEXT        NOT NULL,
                   visited_at TIMESTAMPTZ NOT NULL DEFAULT now(),
                   client    TEXT        NOT NULL
               )"""
        )
        cur.execute(
            """CREATE TABLE IF NOT EXISTS guestbook (
                   id        BIGSERIAL PRIMARY KEY,
                   author    TEXT        NOT NULL,
                   message   TEXT        NOT NULL,
                   created_at TIMESTAMPTZ NOT NULL DEFAULT now()
               )"""
        )
        cur.execute("SELECT count(*) FROM guestbook")
        if cur.fetchone()[0] == 0:
            cur.executemany(
                "INSERT INTO guestbook (author, message) VALUES (%s, %s)",
                [
                    ("DEPI team", "This page is rendered from PostgreSQL, not a hardcoded string."),
                    ("Network tier", "The database sits in an isolated subnet with no internet route."),
                    ("Evidence", "Every visit you make is written to page_visits and counted below."),
                ],
            )
        conn.commit()


def db_health():
    """Prove the database is reachable and answering queries."""
    with connect() as conn, conn.cursor() as cur:
        cur.execute("SELECT version(), current_database(), now()")
        version, dbname, now = cur.fetchone()
        cur.execute("SELECT count(*) FROM page_visits")
        visits = cur.fetchone()[0]
        cur.execute("SELECT count(*) FROM guestbook")
        messages = cur.fetchone()[0]
    return {
        "status": "ok",
        "server": version.split(",")[0],
        "database": dbname,
        "server_time_utc": now.isoformat(),
        "page_visits": visits,
        "guestbook_rows": messages,
    }


PAGE = """<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>DEPI Secure Network Demo</title>
<style>
:root{{--ink:#122c3d;--acc:#0a6469;--bg:#f4f8f7;--card:#fff;--line:#cddcdd}}
*{{box-sizing:border-box}}body{{margin:0;background:var(--bg);color:var(--ink);
font:16px/1.55 "Segoe UI",Arial,sans-serif}}
header{{background:var(--ink);color:#fff;padding:26px 22px}}
header h1{{margin:0;font-size:26px;letter-spacing:-.02em}}
header p{{margin:6px 0 0;opacity:.75;font-size:14px}}
main{{max-width:820px;margin:0 auto;padding:24px 18px 60px}}
.card{{background:var(--card);border:1px solid var(--line);border-radius:10px;
padding:18px 20px;margin-bottom:18px}}
h2{{font-size:15px;text-transform:uppercase;letter-spacing:.08em;color:var(--acc);
margin:0 0 12px}}
.grid{{display:grid;grid-template-columns:repeat(auto-fit,minmax(150px,1fr));gap:12px}}
.metric{{background:#eef6f5;border-radius:8px;padding:12px 14px}}
.metric b{{display:block;font-size:26px;line-height:1.1}}
.metric span{{font-size:12px;color:#4a6875;text-transform:uppercase;letter-spacing:.05em}}
table{{width:100%;border-collapse:collapse;font-size:14px}}
td,th{{text-align:left;padding:8px 6px;border-bottom:1px solid var(--line);vertical-align:top}}
th{{font-size:12px;text-transform:uppercase;letter-spacing:.05em;color:var(--acc)}}
form{{display:flex;gap:8px;flex-wrap:wrap;margin-top:6px}}
input{{flex:1;min-width:150px;padding:9px 11px;border:1px solid var(--line);
border-radius:7px;font:inherit}}
button{{padding:9px 18px;border:0;border-radius:7px;background:var(--acc);
color:#fff;font:inherit;font-weight:600;cursor:pointer}}
code{{background:#eef6f5;padding:1px 5px;border-radius:4px;font-size:13px}}
.ok{{color:#0a6b3d;font-weight:600}}.bad{{color:#a3230f;font-weight:600}}
footer{{text-align:center;font-size:12px;color:#6a8794;padding:10px 18px 40px}}
</style></head><body>
<header><h1>DEPI Secure Network Demo</h1>
<p>Private EC2 behind an HTTPS load balancer &middot; data from RDS PostgreSQL</p></header>
<main>
<div class="card"><h2>Live from the database</h2>
<div class="grid">
<div class="metric"><b>{visits}</b><span>page visits recorded</span></div>
<div class="metric"><b>{messages}</b><span>guestbook entries</span></div>
<div class="metric"><b>{host}</b><span>served by</span></div>
</div>
<p style="margin:14px 0 0;font-size:13px">
Database <code>{dbname}</code> &middot; {server}<br>
Query time: {now}</p></div>
<div class="card"><h2>Guestbook &mdash; written to PostgreSQL</h2>
<table><tr><th>Author</th><th>Message</th><th>When</th></tr>
{rows}
</table>
<form method="POST" action="/add">
<input name="author" placeholder="Your name" required maxlength="60">
<input name="message" placeholder="Leave a message" required maxlength="200">
<button type="submit">Save to database</button>
</form></div>
<div class="card"><h2>Architecture in one line</h2>
<p style="margin:0;font-size:14px">Visitor &rarr; HTTPS :443 &rarr; ALB &rarr; private EC2 :8080
&rarr; TCP 5432 &rarr; isolated PostgreSQL subnet with no internet route.</p></div>
</main>
<footer>Every number on this page was read from the database for this request.</footer>
</body></html>"""


class Handler(BaseHTTPRequestHandler):
    server_version = "depi-demo/1.0"

    def send(self, status, body, mime):
        raw = body.encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(raw)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(raw)

    def record(self, path):
        with connect() as conn, conn.cursor() as cur:
            cur.execute(
                "INSERT INTO page_visits (path, client) VALUES (%s, %s)",
                (path, self.client_address[0]),
            )
            conn.commit()

    def render(self):
        health = db_health()
        with connect() as conn, conn.cursor() as cur:
            cur.execute(
                "SELECT author, message, created_at FROM guestbook ORDER BY id DESC LIMIT 25"
            )
            rows = "".join(
                f"<tr><td>{html.escape(a)}</td><td>{html.escape(m)}</td>"
                f"<td>{t:%Y-%m-%d %H:%M}</td></tr>"
                for a, m, t in cur.fetchall()
            )
        return PAGE.format(
            visits=health["page_visits"],
            messages=health["guestbook_rows"],
            host=os.uname().nodename,
            dbname=health["database"],
            server=health["server"],
            now=health["server_time_utc"],
            rows=rows,
        )

    def do_GET(self):
        path = urlsplit(self.path).path
        try:
            if path == "/health":
                self.send(200, "healthy\n", "text/plain")
            elif path == "/api/status":
                self.record(path)
                self.send(200, json.dumps(db_health(), indent=2) + "\n", "application/json")
            elif path == "/api/visits":
                with connect() as conn, conn.cursor() as cur:
                    cur.execute("SELECT count(*) FROM page_visits")
                    n = cur.fetchone()[0]
                self.send(200, json.dumps({"page_visits": n}) + "\n", "application/json")
            elif path == "/":
                self.record(path)
                self.send(200, self.render(), "text/html; charset=utf-8")
            else:
                self.send(404, "not found\n", "text/plain")
        except Exception as exc:  # surface the failure instead of hiding it
            traceback.print_exc()
            self.send(
                503,
                json.dumps({"status": "error", "database": str(exc).splitlines()[0]}) + "\n",
                "application/json",
            )

    do_HEAD = do_GET

    def do_POST(self):
        path = urlsplit(self.path).path
        if path != "/add":
            return self.send(404, "not found\n", "text/plain")
        length = int(self.headers.get("Content-Length", "0") or 0)
        form = parse_qs(self.rfile.read(min(length, 4096)).decode("utf-8", "replace"))
        author = (form.get("author", [""])[0] or "anonymous").strip()[:60]
        message = (form.get("message", [""])[0] or "").strip()[:200]
        if not message:
            return self.send(400, "message required\n", "text/plain")
        try:
            with connect() as conn, conn.cursor() as cur:
                cur.execute(
                    "INSERT INTO guestbook (author, message) VALUES (%s, %s)",
                    (author, message),
                )
                conn.commit()
        except Exception as exc:
            traceback.print_exc()
            return self.send(503, f"database error: {exc}\n", "text/plain")
        self.send_response(303)
        self.send_header("Location", "/")
        self.end_headers()

    def log_message(self, fmt, *args):
        print(f"{datetime.now(timezone.utc).isoformat()} {self.client_address[0]} {fmt % args}")


if __name__ == "__main__":
    tries = 0
    while tries < 120:
        try:
            init_schema()
            print("schema ready")
            break
        except Exception as exc:
            tries += 1
            print(f"waiting for database ({tries}): {exc}")
            import time
            time.sleep(10)
    else:
        raise SystemExit("database never became available")

    ThreadingHTTPServer(("0.0.0.0", 8080), Handler).serve_forever()
