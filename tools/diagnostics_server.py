#!/usr/bin/env python3
"""Recebe lotes em /diagnostics/v1/batches e serve o painel em /diagnostics.

No app, configure OPERATIONAL_DIAGNOSTICS_ENDPOINT com a URL HTTPS de ingestão.
Em Debug no simulador, a variável MANGACADEMY_DIAGNOSTICS_ENDPOINT aceita HTTP em localhost.
Para expor o serviço via proxy HTTPS, defina MANGACADEMY_DIAGNOSTICS_PANEL_PASSWORD
e use o usuário diagnostics no painel.
"""
import argparse
import base64
import hmac
import json
import os
import re
import sqlite3
import uuid
from contextlib import contextmanager
from datetime import date, timedelta
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

from diagnostics_dashboard import render_dashboard

MAX_BODY = 96_000
RETENTION_DAYS = 30
NAME = re.compile(r"[a-z][a-z0-9_]{0,63}\Z")
BUILD = re.compile(r"[0-9.]{1,32}\Z")
RESULTS = {"success", "empty", "failure", "abandoned", "cancelled", "offline",
           "timeout", "blocked", "unavailable"}
FIELDS = {
    "visit": {"screen", "durationMs"},
    "control": {"screen", "name", "exposed", "activations", "durationMs"},
    "operation": {"screen", "name", "result", "durationMs"},
    "system": {"name", "durationMs", "count"},
    "transition": {"screen", "name"},
    "stall": {"screen", "durationMs"},
}


def validate_batch(raw):
    if not isinstance(raw, dict) or raw.keys() != {"id", "day", "build", "osMajor", "events"}:
        raise ValueError("Invalid batch")
    batch_id = str(uuid.UUID(raw["id"]))
    if batch_id != raw["id"].lower() or not BUILD.fullmatch(raw["build"]):
        raise ValueError("Invalid metadata")
    day = date.fromisoformat(raw["day"])
    today = date.today()
    if raw["day"] != day.isoformat() or not today - timedelta(days=RETENTION_DAYS) <= day <= today + timedelta(days=1):
        raise ValueError("Invalid date")
    if type(raw["osMajor"]) is not int or not 1 <= raw["osMajor"] <= 100:
        raise ValueError("Invalid OS")
    events = raw["events"]
    if not isinstance(events, list) or not 1 <= len(events) <= 100:
        raise ValueError("Invalid event count")
    for event in events:
        validate_event(event)
    return batch_id, day.isoformat(), raw["build"], raw["osMajor"], events


def validate_event(event):
    if not isinstance(event, dict) or event.get("kind") not in FIELDS:
        raise ValueError("Invalid event")
    kind = event["kind"]
    if event.keys() - {"kind"} - FIELDS[kind]:
        raise ValueError("Unexpected field")
    if kind not in {"operation", "system"} and "screen" not in event:
        raise ValueError("Missing screen")
    for key in ("name", "screen"):
        if key in event and (not isinstance(event[key], str) or not NAME.fullmatch(event[key])):
            raise ValueError("Invalid event identifier")
    if kind not in {"visit", "stall"} and "name" not in event:
        raise ValueError("Missing name")
    for key, maximum in (("durationMs", 86_400_000), ("activations", 10_000_000), ("count", 10_000)):
        if key in event and (type(event[key]) is not int or not 0 <= event[key] <= maximum):
            raise ValueError("Invalid integer")
    if kind in {"visit", "operation", "stall"} and "durationMs" not in event:
        raise ValueError("Missing duration")
    if kind == "operation" and event.get("result") not in RESULTS:
        raise ValueError("Invalid result")
    if kind == "control" and (
        type(event.get("exposed")) is not bool or "activations" not in event
        or ("durationMs" in event and (not event["exposed"] or not event["activations"]))
        or (not event["exposed"] and not event["activations"])
    ):
        raise ValueError("Invalid control")
    if kind == "transition" and event["screen"] == event["name"]:
        raise ValueError("Invalid transition")
    if kind == "stall" and event["durationMs"] < 1000:
        raise ValueError("Invalid stall duration")
    if kind == "system" and not event.get("count"):
        raise ValueError("Missing count")


@contextmanager
def connect(path):
    connection = sqlite3.connect(path, timeout=10)
    try:
        connection.execute("PRAGMA foreign_keys = ON")
        with connection:
            yield connection
    finally:
        connection.close()


def initialize(path):
    with connect(path) as db:
        db.execute("PRAGMA journal_mode = WAL")
        db.executescript("""
            CREATE TABLE IF NOT EXISTS batch (
                id TEXT PRIMARY KEY, day TEXT NOT NULL, build TEXT NOT NULL, os_major INTEGER NOT NULL
            );
            CREATE INDEX IF NOT EXISTS batch_day ON batch(day);
            CREATE TABLE IF NOT EXISTS event (
                batch_id TEXT NOT NULL REFERENCES batch(id) ON DELETE CASCADE,
                kind TEXT NOT NULL, screen TEXT, name TEXT, result TEXT,
                duration_ms INTEGER, exposed INTEGER, activations INTEGER, count INTEGER
            );
            CREATE INDEX IF NOT EXISTS event_batch ON event(batch_id);
        """)


def trim(db):
    cutoff = (date.today() - timedelta(days=RETENTION_DAYS)).isoformat()
    db.execute("DELETE FROM batch WHERE day < ?", (cutoff,))


def ingest(path, payload):
    batch_id, day, build, os_major, events = validate_batch(payload)
    with connect(path) as db:
        trim(db)
        inserted = db.execute("INSERT OR IGNORE INTO batch VALUES (?, ?, ?, ?)",
                              (batch_id, day, build, os_major)).rowcount
        if inserted:
            db.executemany("INSERT INTO event VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)", (
                (batch_id, e["kind"], e.get("screen"), e.get("name"), e.get("result"),
                 e.get("durationMs"), e.get("exposed"), e.get("activations"), e.get("count"))
                for e in events
            ))


def dashboard(path, days, build):
    today = date.today()
    cutoff = (today - timedelta(days=days - 1)).isoformat()
    filters = (cutoff, today.isoformat(), build, build)
    with connect(path) as db:
        trim(db)
        builds = [row[0] for row in db.execute("SELECT DISTINCT build FROM batch ORDER BY build DESC")]
        samples = db.execute("""
            SELECT kind, screen, name, result, duration_ms, exposed, activations, count, COUNT(*)
            FROM event JOIN batch ON batch.id = event.batch_id
            WHERE day BETWEEN ? AND ? AND (? = '' OR build = ?)
            GROUP BY kind, screen, name, result, duration_ms, exposed, activations, count
        """, filters).fetchall()
        daily = db.execute("""
            SELECT day, kind, result, COUNT(*) FROM event JOIN batch ON batch.id = event.batch_id
            WHERE day BETWEEN ? AND ? AND (? = '' OR build = ?)
                AND kind IN ('visit', 'operation', 'stall')
            GROUP BY day, kind, result
        """, filters).fetchall()
    return render_dashboard(samples, daily, builds, build, days, today)


class Handler(BaseHTTPRequestHandler):
    def log_message(self, _format, *_args):
        # Não grava IP, URL da requisição nem os cabeçalhos do cliente.
        pass

    def send_content(self, status, content=b"", content_type="text/plain; charset=utf-8", authenticate=False):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(content)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        if authenticate:
            self.send_header("WWW-Authenticate", 'Basic realm="MangaCademy Diagnostics"')
        self.end_headers()
        if content:
            self.wfile.write(content)

    def do_POST(self):
        if self.path != "/diagnostics/v1/batches":
            self.send_content(404)
            return
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            self.send_content(400)
            return
        if not 0 < length <= MAX_BODY:
            self.send_content(413)
            return
        if self.headers.get_content_type() != "application/json":
            self.send_content(415)
            return
        try:
            ingest(self.server.database, json.loads(self.rfile.read(length)))
        except (ValueError, TypeError, AttributeError, RecursionError):
            self.send_content(422)
        except sqlite3.Error:
            self.send_content(503)
        else:
            self.send_content(204)

    def do_GET(self):
        path = urlsplit(self.path)
        if path.path != "/diagnostics":
            self.send_content(404)
            return
        expected = self.server.panel_auth
        if expected and not hmac.compare_digest(self.headers.get("Authorization", "").encode(), expected):
            self.send_content(401, authenticate=True)
            return
        try:
            params = parse_qs(path.query, max_num_fields=10)
            days = int(params.get("days", ["14"])[0])
            build = params.get("build", [""])[0]
            if not 1 <= days <= RETENTION_DAYS or (build and not BUILD.fullmatch(build)):
                raise ValueError()
        except ValueError:
            self.send_content(400)
            return
        try:
            report = dashboard(self.server.database, days, build)
        except sqlite3.Error:
            self.send_content(503)
        else:
            self.send_content(200, report.encode(), "text/html; charset=utf-8")

    def setup(self):
        super().setup()
        self.connection.settimeout(15)


class DiagnosticsServer(ThreadingHTTPServer):
    def handle_error(self, _request, _address):
        # O traceback padrão do socketserver inclui o endereço do cliente.
        pass


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--database", default="diagnostics.sqlite3")
    args = parser.parse_args()
    password = os.environ.get("MANGACADEMY_DIAGNOSTICS_PANEL_PASSWORD")
    if args.host != "127.0.0.1" and not password:
        parser.error("Configure MANGACADEMY_DIAGNOSTICS_PANEL_PASSWORD fora do localhost.")
    initialize(args.database)
    with DiagnosticsServer((args.host, args.port), Handler) as server:
        server.database = args.database
        server.panel_auth = (b"Basic " + base64.b64encode(f"diagnostics:{password}".encode())) if password else None
        print(f"Painel em http://{args.host}:{args.port}/diagnostics", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
