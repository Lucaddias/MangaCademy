import json
import re
import tempfile
import unittest
import uuid
from datetime import date, timedelta
from pathlib import Path

from diagnostics_dashboard import ASSETS, aggregate
from diagnostics_server import dashboard, ingest, initialize, validate_event


class DiagnosticsDashboardTests(unittest.TestCase):
    def test_routes_cover_instrumented_screens(self):
        routes = json.loads((ASSETS / "routes.json").read_text())
        source = ASSETS.parent.parent / "Sources"
        instrumented = {
            name for path in source.rglob("*.swift")
            for name in re.findall(r'\.diagnosticScreen\("([a-z0-9_]+)"\)', path.read_text())
        }
        screens = set(routes["screens"])
        grouped = [screen for group in routes["groups"] for screen in group["screens"]]
        self.assertEqual(instrumented, screens)
        self.assertEqual(len(grouped), len(screens))
        self.assertEqual(set(grouped), screens)
        for _, _, _, destinations in routes["screens"].values():
            self.assertLessEqual(set(destinations), screens)
        for journey in routes["journeys"]:
            for origin, target in zip(journey["steps"], journey["steps"][1:]):
                self.assertIn(target, routes["screens"][origin][3])

    def test_dashboard_preserves_old_batches_and_filters_new_events(self):
        today = date.today()
        original = {"kind": "visit", "screen": "library", "durationMs": 2000}
        transition = {"kind": "transition", "screen": "library", "name": "reader"}
        stall = {"kind": "stall", "screen": "reader", "durationMs": 1800}
        old_batch = self.batch("1.0", today, [original])
        new_batch = self.batch("1.1", today, [original, transition, stall, {"kind": "system", "name": "crash", "count": 3}])
        with tempfile.TemporaryDirectory() as folder:
            database = Path(folder) / "samples.sqlite"
            initialize(database)
            ingest(database, old_batch)
            ingest(database, new_batch)
            ingest(database, new_batch)
            old = self.payload(dashboard(database, 1, "1.0"))
            current = self.payload(dashboard(database, 1, "1.1"))

        self.assertEqual(old["totals"]["visits"], 1)
        self.assertEqual(old["totals"]["transitions"], 0)
        self.assertEqual(current["totals"]["transitions"], 1)
        self.assertEqual(current["screens"]["library"]["outgoing"], [{"screen": "reader", "count": 1}])
        self.assertEqual(current["screens"]["reader"]["stall"]["p95"], 1800)
        self.assertEqual(current["daily"][0]["stalls"], 1)
        self.assertEqual(current["system"][0]["count"], 3)
        self.assertEqual(current["screens"]["reader"]["failed"], 0)

    def test_latency_uses_successes_and_fault_rate_excludes_abandons(self):
        today = date.today()
        samples = [
            ("operation", "reader", "first_page", "success", 150, None, None, None, 1),
            ("operation", "reader", "first_page", "success", 2000, None, None, None, 5),
            ("operation", "reader", "first_page", "timeout", 8000, None, None, None, 2),
            ("operation", "reader", "first_page", "abandoned", 4000, None, None, None, 3),
            ("operation", None, "other", "failure", 2000, None, None, None, 1),
        ]
        panel = aggregate(samples, [], today, 2)
        reader = panel["screens"]["reader"]
        self.assertEqual((reader["attempts"], reader["failed"], reader["abandoned"]), (8, 2, 3))
        self.assertEqual(panel["successfulLatency"]["reader"], 2000)
        self.assertEqual(panel["totals"]["faults"], 3)
        self.assertEqual(panel["unassignedOperations"][0]["name"], "other")
        self.assertEqual(panel["daily"][0]["day"], (today - timedelta(days=1)).isoformat())

    def test_rejects_invalid_new_events(self):
        for event in [
            {"kind": "stall", "screen": "reader", "durationMs": 999},
            {"kind": "stall", "screen": "reader", "durationMs": 1500, "device": "forbidden"},
            {"kind": "transition", "screen": "reader", "name": "reader"},
            {"kind": "transition", "screen": "reader", "name": "library", "durationMs": 4}
        ]:
            with self.subTest(event=event), self.assertRaises(ValueError):
                validate_event(event)

    @staticmethod
    def payload(document):
        match = re.search(r'<script type="application/json" id="telemetry">(.*?)</script>', document, flags=re.S)
        return json.loads(match.group(1))

    @staticmethod
    def batch(build, day, events):
        return {"id": str(uuid.uuid4()), "day": day.isoformat(), "build": build, "osMajor": 27, "events": events}


if __name__ == "__main__":
    unittest.main()
