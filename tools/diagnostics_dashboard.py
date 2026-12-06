"""Prepara os agregados do painel sem levar lotes ou identificadores ao navegador."""
import json
import math
from collections import Counter, defaultdict
from datetime import timedelta
from pathlib import Path
from string import Template

ASSETS = Path(__file__).with_name("diagnostics_ui")
FAULTS = {"failure", "timeout", "offline", "blocked", "unavailable"}


def percentiles(histogram):
    if not histogram:
        return {"p50": None, "p95": None}
    total = sum(histogram.values())
    limits = [math.ceil(total * fraction) for fraction in (0.5, 0.95)]
    values = []
    seen = 0
    for duration, count in sorted(histogram.items()):
        seen += count
        while len(values) < len(limits) and seen >= limits[len(values)]:
            values.append(duration)
        if len(values) == len(limits):
            break
    return dict(zip(("p50", "p95"), values))


def aggregate(samples, daily_samples, today, days):
    visits, stalls, operations, system, success_by_screen = (defaultdict(Counter) for _ in range(5))
    controls = defaultdict(lambda: (Counter(), Counter()))
    transitions = Counter()
    for kind, screen, name, result, duration, exposed, activations, count, size in samples:
        if kind == "visit":
            visits[screen][duration] += size
        elif kind == "stall":
            stalls[screen][duration] += size
        elif kind == "control":
            row, timings = controls[screen, name]
            row.update(shown=size * exposed, engaged=size * bool(activations), taps=size * activations)
            if duration is not None:
                row["usedAfterExposure"] += size
                timings[duration] += size
        elif kind == "operation":
            operations[screen, name, result][duration] += size
            if result == "success":
                success_by_screen[screen][duration] += size
        elif kind == "transition":
            transitions[screen, name] += size
        elif kind == "system":
            system[name][duration] += count * size

    by_screen = defaultdict(lambda: {"controls": [], "operations": [], "incoming": [], "outgoing": []})
    for (screen, name), (row, timings) in controls.items():
        by_screen[screen]["controls"].append({"name": name, **row,
            "usedAfterExposure": row["usedAfterExposure"], **percentiles(timings)})
    for (screen, name, result), timings in operations.items():
        by_screen[screen]["operations"].append({
            "name": name, "result": result, "count": sum(timings.values()), **percentiles(timings)
        })
    for (origin, target), count in transitions.items():
        by_screen[origin]["outgoing"].append({"screen": target, "count": count})
        by_screen[target]["incoming"].append({"screen": origin, "count": count})

    for screen in visits.keys() | stalls.keys():
        by_screen[screen]
    for screen, row in by_screen.items():
        visit_times, stall_times = visits[screen], stalls[screen]
        row.update(visits=sum(visit_times.values()), time=sum(ms * size for ms, size in visit_times.items()),
                   visit=percentiles(visit_times), stalls=sum(stall_times.values()), stall=percentiles(stall_times))
        row["failed"] = sum(op["count"] for op in row["operations"] if op["result"] in FAULTS)
        row["attempts"] = sum(op["count"] for op in row["operations"] if op["result"] not in {"abandoned", "cancelled"})
        row["abandoned"] = sum(op["count"] for op in row["operations"] if op["result"] == "abandoned")

    daily = {(today - timedelta(days=offset)).isoformat(): {"visits": 0, "faults": 0, "stalls": 0}
             for offset in reversed(range(days))}
    for day, kind, result, count in daily_samples:
        if kind == "visit":
            daily[day]["visits"] += count
        elif kind == "operation" and result in FAULTS:
            daily[day]["faults"] += count
        elif kind == "stall":
            daily[day]["stalls"] += count

    successful = sum_histograms(success_by_screen.values())
    return {
        "screens": {screen: row for screen, row in by_screen.items() if screen is not None},
        "daily": [{"day": day, **row} for day, row in daily.items()],
        "system": [{"name": name, "count": sum(hist.values()),
                    **percentiles({ms: size for ms, size in hist.items() if ms is not None})}
                   for name, hist in sorted(system.items())],
        "totals": {
            "screens": sum(bool(row["visits"]) for row in by_screen.values()),
            "visits": sum(row["visits"] for row in by_screen.values()),
            "faults": sum(row["failed"] for row in by_screen.values()),
            "stalls": sum(row["stalls"] for row in by_screen.values()),
            "operationsP95": percentiles(successful)["p95"],
            "transitions": sum(transitions.values()),
        },
        "successfulLatency": {screen: percentiles(hist)["p95"] for screen, hist in success_by_screen.items() if screen is not None},
        "unassignedOperations": by_screen.get(None, {}).get("operations", []),
    }


def sum_histograms(histograms):
    total = Counter()
    for histogram in histograms:
        total.update(histogram)
    return total


def render_dashboard(samples, daily, builds, build, days, today):
    data = aggregate(samples, daily, today, days)
    data.update(builds=builds, build=build, days=days, topology=json.loads((ASSETS / "routes.json").read_text()))
    payload = json.dumps(data, ensure_ascii=False, separators=(",", ":")).replace("<", "\\u003c")
    return Template((ASSETS / "index.html").read_text()).substitute(
        data=payload, css=(ASSETS / "styles.css").read_text(), js=(ASSETS / "dashboard.js").read_text()
    )
